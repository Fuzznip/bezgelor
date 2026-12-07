defmodule BezgelorPortalWeb.RegisterLogTest do
  @moduledoc """
  The sign-up page writes nothing that was typed into its form to the log, at any level, whether the
  event has the expected shape or not.
  """

  use BezgelorPortalWeb.ConnCase, async: false
  @moduletag :database

  import ExUnit.CaptureLog
  import Phoenix.LiveViewTest

  @secret "Sentinel-7Qv!pass"

  setup do
    owner = Ecto.Adapters.SQL.Sandbox.start_owner!(BezgelorDb.Repo, shared: true)
    level = Logger.level()
    Logger.configure(level: :debug)

    on_exit(fn ->
      Logger.configure(level: level)
      Ecto.Adapters.SQL.Sandbox.stop_owner(owner)
    end)

    Process.flag(:trap_exit, true)
    # Sign-up is limited per address and every test here comes from one: leave none of it used.
    Hammer.delete_buckets("registration:127.0.0.1")
    on_exit(fn -> Hammer.delete_buckets("registration:127.0.0.1") end)
    :ok
  end

  defp form_params do
    %{
      "email" => "signup#{System.unique_integer([:positive])}@example.invalid",
      "password" => @secret,
      "password_confirmation" => @secret,
      "terms_accepted" => "true"
    }
  end

  # The log of one event sent to a fresh sign-up page. A page that crashes on the event logs its
  # last message, so a crash counts as part of the log.
  defp log_of(event, params) do
    {:ok, view, _html} = live(build_conn(), ~p"/register")

    capture_log([level: :debug], fn ->
      try do
        render_hook(view, event, params)
      catch
        :exit, _reason -> :ok
      end

      Process.sleep(50)
    end)
  end

  test "typing into the form" do
    refute log_of("validate", %{"registration" => form_params()}) =~ @secret
  end

  test "submitting the form" do
    refute log_of("register", %{"registration" => form_params()}) =~ @secret
  end

  for event <- ["validate", "register"] do
    test "a #{event} event without the form's key" do
      refute log_of(unquote(event), %{"password" => @secret}) =~ @secret
      refute log_of(unquote(event), %{"other" => @secret}) =~ @secret
    end

    test "a #{event} event whose form is not a map" do
      refute log_of(unquote(event), %{"registration" => @secret}) =~ @secret
    end
  end
end
