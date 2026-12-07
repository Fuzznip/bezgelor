defmodule BezgelorPortalWeb.Plugs.LiveViewPost do
  @moduledoc """
  Answers a POST to a LiveView's address with a redirect to the page (303), without reading the
  body. Every other request passes through.
  """
  @behaviour Plug

  import Plug.Conn

  @impl true
  def init(opts), do: opts

  @impl true
  def call(%Plug.Conn{method: "POST"} = conn, _opts) do
    case Phoenix.Router.route_info(BezgelorPortalWeb.Router, "GET", conn.path_info, conn.host) do
      %{phoenix_live_view: _} ->
        conn
        |> put_status(:see_other)
        |> Phoenix.Controller.redirect(to: "/" <> Enum.join(conn.path_info, "/"))
        |> halt()

      _ ->
        conn
    end
  end

  def call(conn, _opts), do: conn
end
