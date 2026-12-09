defmodule CamelotWeb.Layouts do
  @moduledoc """
  This module holds layouts and related functionality
  used by your application.
  """
  use CamelotWeb, :html

  import CamelotWeb.OnboardingComponents

  alias Camelot.Accounts.MagicLink

  # Embed all files in layouts/* within this module.
  # The default root.html.heex file contains the HTML
  # skeleton of your application, namely HTML headers
  # and other static content.
  embed_templates "layouts/*"

  @doc "Value for the root element's `data-magic-link` attribute."
  @spec magic_link_flag() :: String.t()
  def magic_link_flag, do: flag(MagicLink.enabled?())

  defp flag(true), do: "on"
  defp flag(false), do: "off"

  @doc """
  Shows the flash group with standard titles and content.

  ## Examples

      <.flash_group flash={@flash} />
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  def flash_group(assigns) do
    ~H"""
    <div id={@id} aria-live="polite">
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />

      <.flash
        id="client-error"
        kind={:error}
        title={gettext("We can't find the internet")}
        phx-disconnected={show(".phx-client-error #client-error") |> JS.remove_attribute("hidden")}
        phx-connected={hide("#client-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>

      <.flash
        id="server-error"
        kind={:error}
        title={gettext("Something went wrong!")}
        phx-disconnected={show(".phx-server-error #server-error") |> JS.remove_attribute("hidden")}
        phx-connected={hide("#server-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>
    </div>
    """
  end

  @doc """
  First letter of the user's email, uppercased, for the avatar menu.
  """
  @spec user_initial(map()) :: String.t()
  def user_initial(%{email: email}) do
    email |> to_string() |> String.first() |> String.upcase()
  end

  @doc """
  Builds the docs site URL for the current endpoint.
  """
  @spec docs_url() :: String.t()
  def docs_url, do: docs_url(CamelotWeb.Endpoint.url())

  @doc """
  Builds the docs site URL from a base URL.

  The docs live on the `docs.` subdomain of the deployment's base domain.
  Production serves the app from `app.camelotai.tech` while the docs are on
  `docs.camelotai.tech`, so a leading `app.` label is replaced rather than
  prefixed.
  """
  @spec docs_url(String.t()) :: String.t()
  def docs_url(base_url) do
    uri = URI.parse(base_url)

    URI.to_string(%{uri | host: docs_host(uri.host)})
  end

  @spec docs_host(String.t()) :: String.t()
  defp docs_host("app." <> base), do: "docs." <> base
  defp docs_host(host), do: "docs." <> host

  @default_docs_description "🏰 Camelot AI documentation"

  @doc """
  Meta description for the docs root layout: the page's own front-matter
  description when there is one, then the controller-assigned
  `:page_description` (index), else the default tagline.
  """
  @spec meta_description(map()) :: String.t()
  def meta_description(assigns) do
    case assigns[:page] do
      %{description: description} when is_binary(description) ->
        description

      _ ->
        assigns[:page_description] || @default_docs_description
    end
  end

  @doc """
  Absolute canonical URL for a docs request: the configured docs base
  URL plus the request path, without any query string.
  """
  @spec canonical_url(map()) :: String.t()
  def canonical_url(%{conn: conn}), do: docs_url() <> conn.request_path
  def canonical_url(_assigns), do: docs_url() <> "/"

  @doc "Open Graph type: `article` on a docs page, `website` elsewhere."
  @spec og_type(map()) :: String.t()
  def og_type(%{page: _page}), do: "article"
  def og_type(_assigns), do: "website"

  @doc """
  Provides dark vs light theme toggle based on themes defined in app.css.

  See <head> in root.html.heex which applies the theme before page load.
  """
  def theme_toggle(assigns) do
    ~H"""
    <div class="card relative flex flex-row items-center border-2 border-base-300 bg-base-300 rounded-full">
      <div class="absolute w-1/3 h-full rounded-full border-1 border-base-200 bg-base-100 brightness-200 left-0 [[data-theme=light]_&]:left-1/3 [[data-theme=dark]_&]:left-2/3 transition-[left]" />

      <button
        class="flex p-2 cursor-pointer w-1/3"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="system"
      >
        <.icon name="hero-computer-desktop-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>

      <button
        class="flex p-2 cursor-pointer w-1/3"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="light"
      >
        <.icon name="hero-sun-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>

      <button
        class="flex p-2 cursor-pointer w-1/3"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="dark"
      >
        <.icon name="hero-moon-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>
    </div>
    """
  end
end
