defmodule BezgelorPortalWeb.FormMethodTest do
  @moduledoc "Every form in the portal submits by POST (or closes a dialog)."
  use BezgelorPortalWeb.ConnCase, async: true

  @moduletag :no_client_data

  @lib Path.expand("../../lib", __DIR__)

  test "every form tag says method=post or method=dialog" do
    forms =
      for file <- sources(), {line, tag} <- form_tags(File.read!(file)) do
        {"#{Path.relative_to(file, @lib)}:#{line}", tag}
      end

    # The scanner still finds the forms.
    assert length(forms) > 100
    assert [] == for({where, tag} <- forms, not (tag =~ ~r/\smethod="(post|dialog)"/), do: where)
  end

  test "nothing gives a form the GET method" do
    for file <- sources() do
      refute File.read!(file) =~ ~r/formmethod=|method="get"|method=\{/i, file
    end
  end

  test "the rendered sign-in and registration pages post", %{conn: conn} do
    for path <- ["/login", "/register"] do
      tags = conn |> get(path) |> html_response(200) |> form_tags()
      assert tags != []
      for {_line, tag} <- tags, do: assert(tag =~ ~s(method="post"), "#{path}: #{tag}")
    end
  end

  describe "a POST to a LiveView page" do
    test "redirects to the page, without the query string", %{conn: conn} do
      for path <- ["/login", "/register", "/auth/totp-verify", "/settings", "/admin/users/1"] do
        conn = post(conn, path <> "?a=b", %{"form" => %{"field" => "x"}})
        assert redirected_to(conn, 303) == path
      end
    end

    test "leaves other unknown POSTs not found", %{conn: conn} do
      for path <- ["/", "/features", "/no-such-page"] do
        assert post(conn, path, %{}).status == 404
      end
    end
  end

  test "the web server's logs leave out query strings" do
    deploy = Path.expand("../../../../deploy", __DIR__)

    for {file, fields} <- [
          {"caddy-site.tmpl", ~w(request>uri request>headers>Referer resp_headers>Location)},
          {"Caddyfile", ~w(request>uri request>headers>Referer)}
        ],
        text = File.read!(Path.join(deploy, file)),
        field <- fields do
      assert text =~ field <> ~S| regexp \?.* ""|, "#{file}: #{field}"
    end
  end

  defp sources, do: Path.wildcard(Path.join(@lib, "**/*.{ex,heex}"))

  # The opening tags of `<form>` and `<.form>`, with their line numbers. A `>` inside quotes or
  # braces does not end a tag; a tag written in backticks is documentation.
  defp form_tags(source) do
    for [{start, length}] <- Regex.scan(~r/(?<!`)<\.?form(?=[\s>\/])/, source, return: :index) do
      <<before::binary-size(start), tag::binary-size(length), attrs::binary>> = source
      {length(String.split(before, "\n")), tag <> tag_end(attrs, 0, nil, "")}
    end
  end

  defp tag_end("", _depth, _quote, acc), do: acc
  defp tag_end(<<q, rest::binary>>, depth, q, acc), do: tag_end(rest, depth, nil, acc <> <<q>>)

  defp tag_end(<<c, rest::binary>>, depth, quote, acc) when quote != nil,
    do: tag_end(rest, depth, quote, acc <> <<c>>)

  defp tag_end(<<?>, _::binary>>, 0, nil, acc), do: acc <> ">"

  defp tag_end(<<?{, rest::binary>>, depth, nil, acc),
    do: tag_end(rest, depth + 1, nil, acc <> "{")

  defp tag_end(<<?}, rest::binary>>, depth, nil, acc),
    do: tag_end(rest, depth - 1, nil, acc <> "}")

  defp tag_end(<<c, rest::binary>>, depth, nil, acc) when c in [?", ?'],
    do: tag_end(rest, depth, c, acc <> <<c>>)

  defp tag_end(<<c, rest::binary>>, depth, nil, acc), do: tag_end(rest, depth, nil, acc <> <<c>>)
end
