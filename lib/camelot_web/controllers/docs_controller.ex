defmodule CamelotWeb.DocsController do
  @moduledoc """
  Serves the public documentation site (`docs.` host). Content is
  compiled from markdown at build time by `Camelot.Docs`; these actions
  just look pages up and render them — no database access.
  """
  use CamelotWeb, :controller

  alias Camelot.Docs
  alias CamelotWeb.Layouts

  @index_description "Camelot AI is an open-source agent harness that runs " <>
                       "Claude Code, Codex, Kimi Code, Antigravity and " <>
                       "OpenCode on your GitHub issues, each in its own " <>
                       "container."

  @llms_summary "Camelot AI runs coding agents (Claude Code, Kimi Code, " <>
                  "Codex, Antigravity, OpenCode) on your GitHub issues behind a plan-approval gate, " <>
                  "self-hosted or in the Cloud."

  @spec index(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def index(conn, _params) do
    conn
    |> assign(:tree, Docs.tree())
    |> assign(:current, nil)
    |> assign(:page_description, @index_description)
    |> render(:index)
  end

  @spec show(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def show(conn, %{"path" => segments}) do
    render_page(conn, Docs.get_page(Enum.join(segments, "/")))
  end

  @doc """
  XML sitemap listing the docs index and every published page. Pages are
  baked into the release, so there is no `lastmod`.
  """
  @spec sitemap(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def sitemap(conn, _params) do
    base = Layouts.docs_url()

    urls =
      Enum.map(["/" | Enum.map(Docs.all_pages(), &"/#{&1.slug}")], fn path ->
        "  <url><loc>#{base}#{path}</loc></url>"
      end)

    body =
      [
        ~s(<?xml version="1.0" encoding="UTF-8"?>),
        ~s(<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">),
        urls,
        "</urlset>"
      ]
      |> List.flatten()
      |> Enum.join("\n")

    conn
    |> put_resp_content_type("application/xml")
    |> send_resp(200, body <> "\n")
  end

  @doc """
  Machine-readable docs index in the llmstxt.org shape: a title, a
  one-line summary, then one section per top-level category with a link
  and description per page.
  """
  @spec llms(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def llms(conn, _params) do
    base = Layouts.docs_url()
    tree = Docs.tree()

    sections =
      Enum.map(tree.children, fn category ->
        entries =
          Enum.map(category.pages, fn page ->
            "- [#{page.title}](#{base}/#{page.slug}): #{page.description}"
          end)

        Enum.join(["## #{category.label}" | entries], "\n")
      end)

    body =
      Enum.join(["# Camelot AI Docs", "", "> #{@llms_summary}", "" | sections], "\n")

    conn
    |> put_resp_content_type("text/plain", "utf-8")
    |> send_resp(200, body <> "\n")
  end

  @spec render_page(Plug.Conn.t(), {:ok, Docs.Page.t()} | :error) :: Plug.Conn.t()
  defp render_page(conn, {:ok, page}) do
    conn
    |> assign(:tree, Docs.tree())
    |> assign(:current, page.slug)
    |> assign(:page, page)
    |> assign(:page_title, page.title)
    |> render(:show)
  end

  defp render_page(conn, :error) do
    conn
    |> put_status(:not_found)
    |> put_root_layout(html: false)
    |> put_view(CamelotWeb.ErrorHTML)
    |> render(:"404")
  end
end
