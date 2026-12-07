defmodule BezgelorAuth.Sts.Handler.AuthHandler do
  @moduledoc """
  Handler for /Auth/* endpoints.

  Implements SRP6 authentication flow:
  1. LoginStart - Client sends email, server returns salt and B
  2. KeyData - Client sends A and M1, server verifies and returns M2
  3. LoginFinish - Complete login; with 2FA the reply may ask for the
     2-Step Verification code first (`BezgelorAuth.Sts.TwoStep`), and the
     client sends LoginFinish again after `/Auth/VerifySecondaryAuth`
  4. RequestGameToken - Get token to pass to realm server
  """

  require Logger

  alias BezgelorAuth.Sts.{Packet, Session, TwoStep}
  alias BezgelorDb.Accounts

  # STS error code 3320 at /Auth/LoginStart: the client's LoginStart callback
  # (decompiled 0x1400b2f20) turns it into login event 0x22, whose handler
  # (0x140037220) shows text 758613, "The email address associated with this
  # NCSOFT account has not yet been verified. Please follow the directions in
  # the verification email sent to you at the time of account creation.", with
  # the same form reset as the 3002 refusal (docs/research/2026-10-11-game-2fa.md,
  # the error-text table).
  @error_email_not_verified 3320

  @doc """
  Handle /Auth/LoginStart

  Request body contains email.
  Response contains salt and B as base64-encoded binary.

  Refused before any SRP exchange: an unknown email (3002), a banned or
  suspended account (3002), and an account whose email is not verified yet
  (3320, the client's "email address ... has not yet been verified" text).
  """
  @spec handle_login_start(Packet.t(), Session.t()) ::
          {:ok, binary(), Session.t()}
          | {:error, integer(), String.t(), Session.t()}
          | {:error, integer(), String.t(), integer(), Session.t()}
  def handle_login_start(packet, session) do
  # :login_start / :key_exchanged / :authenticated: the client restarting the
  # login on the same connection - back at its login form after a refused
  # code, or after a later stage failed (the realm server refused it, a world
  # connection broke) and it tries again on the connection it still holds.
  # An authenticated session restarts from scratch: start_login/2 clears the
  # SRP proof, the session key and any pending second factor.
  if session.state not in [:connected, :login_start, :key_exchanged, :authenticated] do
    {:error, 400, "Bad Request", session}
  else
      # Parse the request body to get email
      case parse_login_start_request(packet.body) do
        {:ok, email} ->
          Logger.debug("[STS] LoginStart for: #{email}")

          case Accounts.get_by_email(email) do
            nil ->
              Logger.debug("[STS] Account not found: #{email}")
              failed(session, :unknown_account, %{email_hash: Bezgelor.Events.Ip.hash_value(email)})
              # 401 (not 400): Packet.error_response maps it to STS error code
              # 3002, the only refusal LoginStart's error may carry (the client
              # shows "Invalid account name or password"); 400 maps to no error
              # code and the client shows "Unhandled NC Platform Error 15"
              # (bez-k91).
              {:error, 401, "Invalid credentials", session}

            %{deleted_at: closed_at} = account when closed_at != nil ->
              Logger.info("[STS] login refused: account closed", account_id: account.id)
              failed(session, :closed, %{account_id: account.id})
              # As a banned account: the client shows "Invalid account name or password".
              {:error, 403, "Account closed", session}

            account ->
              # Check if account is banned or suspended
              case Accounts.check_suspension(account) do
                {:error, :account_banned} ->
                  Logger.debug("[STS] Account is banned: #{email}")
                  failed(session, :banned, %{account_id: account.id})
                  {:error, 403, "Account banned", session}

                {:error, {:account_suspended, days}} ->
                  Logger.debug("[STS] Account is suspended: #{email} (#{days} days remaining)")
                  failed(session, :suspended, %{account_id: account.id, days: days})
                  {:error, 403, "Account suspended", session}

                :ok ->
                  case Accounts.check_email_verified(account) do
                    :ok ->
                      {:ok, new_session, salt, public_b} = Session.start_login(session, account)
                      new_session = %{new_session | typed_email: email}
                      response = build_login_start_response(salt, public_b)
                      {:ok, response, new_session}

                    {:error, :email_not_verified} ->
                      # Refused here, before the password proof: no SRP exchange, no session
                      # key and no game token, and the reply is the same whatever password
                      # was typed, so it tells nothing about the password. The client shows
                      # its own text for 3320 at LoginStart (text 758613: "The email address
                      # associated with this NCSOFT account has not yet been verified...").
                      Logger.info("[STS] login refused: email not verified", account_id: account.id)
                      failed(session, :email_not_verified, %{account_id: account.id})
                      {:error, 403, "Email not verified", @error_email_not_verified, session}
                  end
              end
          end

        {:error, reason} ->
          Logger.warning("[STS] Invalid LoginStart request: #{inspect(reason)}")
          {:error, 400, "Bad Request", session}
      end
    end
  end

  # A refused login on the event stream (gross abuse detection counts these).
  defp failed(session, reason, attrs) do
    Bezgelor.Events.emit(:session_login_failed, Map.merge(attrs, %{server: :auth, reason: reason, ip: session.client_ip}))
  end

  @doc """
  Handle /Auth/KeyData

  Client sends A and M1, we verify and return M2.
  """
  @spec handle_key_data(Packet.t(), Session.t()) :: {:ok_init_encryption, binary(), Session.t()} | {:error, integer(), String.t(), Session.t()}
  def handle_key_data(packet, session) do
    if session.state != :login_start do
      {:error, 400, "Bad Request", session}
    else
      case parse_key_data_request(packet.body) do
        {:ok, client_public_a, client_proof_m1} ->
          case Session.key_exchange(session, client_public_a, client_proof_m1) do
            {:ok, new_session, server_proof_m2} ->
              response = build_key_data_response(server_proof_m2)
              # Signal that encryption should be initialized after sending this response
              {:ok_init_encryption, response, new_session}

            {:error, :invalid_proof} ->
              failed(session, :bad_password, %{account_id: session.account && session.account.id})
              Logger.warning("[STS] Invalid client proof M1 - SRP6 authentication failed")
              Logger.warning("[STS] Typed email versus the account's: " <> email_shape(session))
              Logger.warning("[STS] This usually means the password is wrong or the account was created with incompatible SRP6 credentials")
              {:error, 401, "Invalid credentials", session}

            {:error, reason} ->
              Logger.warning("[STS] Key exchange error: #{inspect(reason)}")
              {:error, 500, "Internal error", session}
          end

        {:error, reason} ->
          Logger.warning("[STS] Invalid KeyData request: #{inspect(reason)}")
          {:error, 400, "Bad Request", session}
      end
    end
  end

  @doc """
  Handle /Auth/LoginFinish

  Complete the login process.
  """
  @spec handle_login_finish(Packet.t(), Session.t()) :: {:ok, binary(), Session.t()} | {:error, integer(), String.t(), Session.t()}
  def handle_login_finish(packet, session) do
    if session.state != :key_exchanged do
      # Only after the SRP6 proof: LoginStart alone (an email) must never
      # lead to a game token.
      Logger.warning("[STS] LoginFinish before the password proof (state #{session.state})")
      {:error, 401, "Unauthorized", session}
    else
      case TwoStep.login_finish(session, packet.body) do
        {:finish, session} ->
          {:ok, new_session} = Session.finish_login(session)
          Logger.info("[STS] login complete", account_id: new_session.account.id)

          Bezgelor.Events.emit(:session_login, %{
            server: :auth,
            account_id: new_session.account.id,
            ip: new_session.client_ip
          })

          {:ok, build_login_finish_response(new_session.account), new_session}

        {:challenge, body, session} ->
          {:ok, body, session}

        {:refuse, code, _reason, session} ->
          {:error, 403, "Forbidden", code, session}
      end
    end
  end

  @doc """
  Handle /Auth/RequestGameToken

  Return a game token that the client will pass to the realm server.
  """
  @spec handle_request_game_token(Packet.t(), Session.t()) :: {:ok, binary(), Session.t()} | {:error, integer(), String.t(), Session.t()}
  def handle_request_game_token(_packet, session) do
    if session.state != :authenticated do
      {:error, 401, "Unauthorized", session}
    else
      # Get both token formats:
      # - game_token: GUID string for client (e.g., "e88d09e6-eced-85e4-...")
      # - game_token_raw: Raw hex for database matching client bytes (e.g., "E6098DE8...")
      game_token = Session.get_game_token(session)
      game_token_raw = Session.get_game_token_raw(session)

      # Store the RAW format in database - this matches what client sends to realm server
      account = session.account
      {:ok, _} = Accounts.update_game_token(account, game_token_raw)

      # Send the GUID string format to client
      response = build_game_token_response(game_token)
      {:ok, response, session}
    end
  end

  # Request parsing helpers

  # How the email the client typed differs from the stored one (never the password): the proof is made from the
  # typed text, so a different letter case or a stray space explains a refused proof.
  defp email_shape(%{typed_email: typed, account: %{email: stored}}) when is_binary(typed) and is_binary(stored) do
    "typed_length=#{String.length(typed)} stored_length=#{String.length(stored)} " <>
      "exact=#{typed == stored} same_ignoring_case=#{String.downcase(typed) == String.downcase(stored)} " <>
      "typed_has_upper=#{typed != String.downcase(typed)} typed_has_space=#{typed != String.trim(typed) or String.contains?(typed, " ")} " <>
      "typed_non_ascii=#{not String.match?(typed, ~r/\A[\x00-\x7F]*\z/)}"
  end

  defp email_shape(_), do: "unknown"

  defp parse_login_start_request(body) do
    # The request body is XML-like or just contains the email
    # For simplicity, try to extract email from XML or plain text
    cond do
      String.contains?(body, "<LoginName>") ->
        case Regex.run(~r/<LoginName>([^<]+)<\/LoginName>/, body) do
          [_, email] -> {:ok, String.trim(email)}
          _ -> {:error, :invalid_format}
        end

      String.contains?(body, "LoginName=") ->
        case Regex.run(~r/LoginName=([^\s&]+)/, body) do
          [_, email] -> {:ok, String.trim(email)}
          _ -> {:error, :invalid_format}
        end

      # Try base64 decode as binary format
      true ->
        try do
          decoded = Base.decode64!(body)
          # Binary format: length (4 bytes) + email bytes
          <<email_len::little-32, email_bytes::binary-size(email_len), _rest::binary>> = decoded
          {:ok, email_bytes}
        rescue
          _ ->
            # Last resort: treat the whole body as email
            if String.contains?(body, "@") do
              {:ok, String.trim(body)}
            else
              {:error, :invalid_format}
            end
        end
    end
  end

  defp parse_key_data_request(body) do
    try do
      # Client sends XML: <Request><KeyData>base64data</KeyData></Request>
      key_data =
        case Regex.run(~r/<KeyData>([^<]+)<\/KeyData>/, body) do
          [_, data] -> data
          _ -> body  # Fallback to raw body
        end

      # Base64 decode the key data
      decoded = Base.decode64!(key_data)
      # Binary format: A_len (4 bytes) + A + M1_len (4 bytes) + M1
      <<a_len::little-32, client_a::binary-size(a_len),
        m1_len::little-32, client_m1::binary-size(m1_len), _rest::binary>> = decoded
      {:ok, client_a, client_m1}
    rescue
      _ -> {:error, :invalid_format}
    end
  end

  # Response building helpers

  defp build_login_start_response(salt, public_b) do
    # Format: XML with base64(salt_len + salt + b_len + b)
    salt_len = byte_size(salt)
    b_len = byte_size(public_b)

    data = <<salt_len::little-32, salt::binary, b_len::little-32, public_b::binary>>
    key_data = Base.encode64(data)

    "<Reply><KeyData>#{key_data}</KeyData></Reply>"
  end

  defp build_key_data_response(server_proof_m2) do
    # Format: XML with base64(m2_len + m2)
    m2_len = byte_size(server_proof_m2)
    data = <<m2_len::little-32, server_proof_m2::binary>>
    key_data = Base.encode64(data)

    "<Reply><KeyData>#{key_data}</KeyData></Reply>"
  end

  defp build_login_finish_response(_account) do
    # Return XML with account info (no XML declaration per NexusForever)
    "<Reply>\n<LocationId></LocationId>\n<UserId></UserId>\n<UserCenter>0</UserCenter>\n<UserName></UserName>\n<AccessMask>1</AccessMask>\n</Reply>"
  end

  defp build_game_token_response(game_token) do
    # Return XML with game token (no XML declaration per NexusForever)
    "<Reply>\n<Token>#{game_token}</Token>\n</Reply>"
  end
end
