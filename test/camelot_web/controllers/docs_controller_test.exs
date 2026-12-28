defmodule CamelotWeb.DocsControllerTest do
  use CamelotWeb.ConnCase, async: true

  # Requests to the public docs site come in on the `docs.` host.
  setup %{conn: conn} do
    {:ok, conn: %{conn | host: "docs.localhost"}}
  end

  describe "GET / (index)" do
    test "renders the category tree of published pages", %{conn: conn} do
      conn = get(conn, "/")
      body = html_response(conn, 200)

      assert body =~ "Self Hosting"
      assert body =~ "GitHub App"
      assert body =~ "Cloud"
      assert body =~ "Guides"
      # internal (unpublished) docs never appear
      refute body =~ "Session adoption"
    end

    test "renders Sign In and Sign Up links to the main host", %{conn: conn} do
      body = conn |> get("/") |> html_response(200)
      sign_in_href = ~s(href="#{CamelotWeb.Endpoint.url()}/sign-in")

      assert body =~ sign_in_href
      assert body =~ "Sign In"
      assert body =~ "Sign Up"
    end

    test "is cacheable: sets cache-control and sets no cookie", %{conn: conn} do
      conn = get(conn, "/")

      assert ["public, max-age=0, s-maxage=" <> _] =
               get_resp_header(conn, "cache-control")

      assert get_resp_header(conn, "set-cookie") == []
    end
  end

  describe "GET /*path (show)" do
    test "renders a page addressed by a multi-segment slug", %{conn: conn} do
      conn = get(conn, "/self-hosting/cluster-runners")
      body = html_response(conn, 200)

      assert body =~ "Cluster runners"
      # rendered markdown, not raw
      assert body =~ "<h1>"
      assert body =~ ~s(href="#{CamelotWeb.Endpoint.url()}/sign-in")
    end

    test "returns 404 for an unknown slug", %{conn: conn} do
      conn = get(conn, "/self-hosting/does-not-exist")
      assert response(conn, 404)
    end

    test "renders the cloud get-started page", %{conn: conn} do
      conn = get(conn, "/cloud/get-started")
      body = html_response(conn, 200)

      assert body =~ "Get Started"
      assert body =~ "<h1>"
    end

    test "renders the .camelot folder guide", %{conn: conn} do
      conn = get(conn, "/guides/camelot-folder")
      body = html_response(conn, 200)

      assert body =~ "The .camelot folder"
      assert body =~ "<h1>"
    end

    test "renders the coding agent tools comparison page", %{conn: conn} do
      conn = get(conn, "/compare/coding-agent-tools")
      body = html_response(conn, 200)

      assert body =~ "Camelot AI vs Vibe Kanban, Pi, Oh My Pi and OpenRig"
      assert body =~ "<h1>"
    end

    test "uses the page description, canonical link and Open Graph tags",
         %{conn: conn} do
      conn = get(conn, "/migration/from-vibe-kanban")
      body = html_response(conn, 200)

      page = Camelot.Docs.get_page!("migration/from-vibe-kanban")
      docs_url = CamelotWeb.Layouts.docs_url()
      page_url = docs_url <> "/" <> page.slug

      assert body =~ ~s(<meta name="description" content="#{page.description}")
      assert body =~ ~s(<link rel="canonical" href="#{page_url}")

      assert body =~
               ~s(<meta property="og:title" content="#{page.title} · Camelot AI Docs")

      assert body =~ ~s(<meta property="og:description" content="#{page.description}")
      assert body =~ ~s(<meta property="og:url" content="#{page_url}")
      assert body =~ ~s(<meta property="og:type" content="article")
      assert body =~ ~s(<meta property="og:site_name" content="Camelot AI Docs")
      assert body =~ ~s(<meta name="twitter:card" content="summary")
    end

    test "index has a description, canonical link and website OG type",
         %{conn: conn} do
      conn = get(conn, "/")
      body = html_response(conn, 200)

      docs_url = CamelotWeb.Layouts.docs_url()

      assert body =~
               ~s(<meta name="description" content="Camelot AI is an open-source agent harness)

      assert body =~ ~s(<link rel="canonical" href="#{docs_url}/")
      assert body =~ ~s(<meta property="og:type" content="website")
      assert body =~ ~s(<meta property="og:url" content="#{docs_url}/")
    end
  end

  describe "SEO and JSON-LD" do
    test "a migration guide has a clean title without emoji", %{conn: conn} do
      conn = get(conn, "/migration/from-vibe-kanban")
      body = html_response(conn, 200)

      assert body =~
               ~s(<title>Migrate from Vibe Kanban · Camelot AI Docs</title>)

      refute body =~ ~s(<title>🏰)
      refute body =~ ~s(og:title" content="🏰)
    end

    test "the index title is Camelot AI Docs", %{conn: conn} do
      conn = get(conn, "/")
      body = html_response(conn, 200)

      assert body =~ ~s(<title>Camelot AI Docs</title>)
    end

    test "a migration guide contains a TechArticle JSON-LD block", %{conn: conn} do
      conn = get(conn, "/migration/from-vibe-kanban")
      body = html_response(conn, 200)

      assert body =~ ~s("@type":"TechArticle")
      assert body =~ ~s("headline")
      assert body =~ ~s("description")
      assert body =~ ~s("url")
    end

    test "the TechArticle JSON-LD encodes the page title and URL", %{conn: conn} do
      conn = get(conn, "/migration/from-vibe-kanban")
      body = html_response(conn, 200)

      page = Camelot.Docs.get_page!("migration/from-vibe-kanban")
      page_url = CamelotWeb.Layouts.docs_url() <> "/" <> page.slug

      assert body =~ ~s("headline":"#{page.title}")
      assert body =~ ~s("url":"#{page_url}")
    end

    test "a migration guide contains a BreadcrumbList JSON-LD block",
         %{conn: conn} do
      conn = get(conn, "/migration/from-vibe-kanban")
      body = html_response(conn, 200)

      assert body =~ ~s("BreadcrumbList")
    end

    test "the index contains a WebSite JSON-LD block", %{conn: conn} do
      conn = get(conn, "/")
      body = html_response(conn, 200)

      assert body =~ ~s("WebSite")
    end

    test "every docs page links to the Camelot AI landing", %{conn: conn} do
      for path <- ["/", "/migration/from-vibe-kanban"] do
        body = conn |> get(path) |> html_response(200)

        assert body =~ ~s(href="https://camelotai.tech/")
      end
    end

    test "every docs page links to the author's Ko-fi page", %{conn: conn} do
      for path <- ["/", "/migration/from-vibe-kanban"] do
        body = conn |> get(path) |> html_response(200)

        assert body =~ ~s(href="https://ko-fi.com/war1and")
        assert body =~ "Support the author on Ko-fi"
      end
    end
  end

  describe "GET /sitemap.xml" do
    test "lists the comparison page", %{conn: conn} do
      conn = get(conn, "/sitemap.xml")

      assert response(conn, 200)

      docs_url = CamelotWeb.Layouts.docs_url()

      assert conn.resp_body =~
               "<loc>#{docs_url}/compare/coding-agent-tools</loc>"
    end

    test "lists the index and every published page as XML", %{conn: conn} do
      conn = get(conn, "/sitemap.xml")

      assert response(conn, 200)
      assert ["application/xml" <> _] = get_resp_header(conn, "content-type")

      assert ["public, max-age=0, s-maxage=" <> _] =
               get_resp_header(conn, "cache-control")

      body = conn.resp_body
      docs_url = CamelotWeb.Layouts.docs_url()

      assert body =~ "<loc>#{docs_url}/</loc>"

      for page <- Camelot.Docs.all_pages() do
        assert body =~ "<loc>#{docs_url}/#{page.slug}</loc>"
      end
    end
  end

  describe "GET /llms.txt" do
    test "lists the comparison page", %{conn: conn} do
      conn = get(conn, "/llms.txt")

      assert response(conn, 200)

      docs_url = CamelotWeb.Layouts.docs_url()

      assert conn.resp_body =~
               "[Camelot AI vs Vibe Kanban, Pi, Oh My Pi and OpenRig]" <>
                 "(#{docs_url}/compare/coding-agent-tools)"
    end

    test "returns a plain-text llms.txt with page links", %{conn: conn} do
      conn = get(conn, "/llms.txt")

      assert response(conn, 200)
      assert ["text/plain" <> _] = get_resp_header(conn, "content-type")

      body = conn.resp_body
      docs_url = CamelotWeb.Layouts.docs_url()

      assert body =~ "# Camelot AI Docs"
      assert body =~ "## Migration"
      assert body =~ "[Migrate from Vibe Kanban](#{docs_url}/migration/from-vibe-kanban)"
    end
  end

  describe "PostHog" do
    setup do
      enable = Application.get_env(:posthog, :enable)
      api_key = Application.get_env(:posthog, :api_key)
      api_host = Application.get_env(:posthog, :api_host)

      on_exit(fn ->
        Application.put_env(:posthog, :enable, enable)
        Application.put_env(:posthog, :api_key, api_key)
        Application.put_env(:posthog, :api_host, api_host)
      end)

      :ok
    end

    test "index includes the posthog config and docs.js script when enabled", %{conn: conn} do
      Application.put_env(:posthog, :enable, true)
      Application.put_env(:posthog, :api_key, "phc_test")
      Application.put_env(:posthog, :api_host, "https://us.i.posthog.com")

      body = conn |> get("/") |> html_response(200)

      assert body =~ ~s(id="posthog-config")
      assert body =~ "/assets/js/docs.js"
    end

    test "show includes the posthog config and docs.js script when enabled", %{conn: conn} do
      Application.put_env(:posthog, :enable, true)
      Application.put_env(:posthog, :api_key, "phc_test")
      Application.put_env(:posthog, :api_host, "https://us.i.posthog.com")

      body = conn |> get("/self-hosting/cluster-runners") |> html_response(200)

      assert body =~ ~s(id="posthog-config")
      assert body =~ "/assets/js/docs.js"
    end

    test "index omits the posthog config when disabled", %{conn: conn} do
      Application.put_env(:posthog, :enable, false)

      body = conn |> get("/") |> html_response(200)

      refute body =~ ~s(id="posthog-config")
    end

    test "still sets no cookie and a cache-control header when enabled", %{conn: conn} do
      Application.put_env(:posthog, :enable, true)
      Application.put_env(:posthog, :api_key, "phc_test")
      Application.put_env(:posthog, :api_host, "https://us.i.posthog.com")

      conn = get(conn, "/")

      assert ["public, max-age=0, s-maxage=" <> _] =
               get_resp_header(conn, "cache-control")

      assert get_resp_header(conn, "set-cookie") == []
    end
  end
end
