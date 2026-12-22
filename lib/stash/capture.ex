defmodule Stash.Capture do
  @moduledoc """
  Turns typed or pasted text into a saved link or note. Used by the capture
  box, the API, and through it the browser extension and Windows scripts.
  """

  alias Stash.Items

  @doc """
  Saves `text` as a link when it is one, otherwise as a note. Trailing
  `#tags` become tags, added to `extra_tags`.

  Options: `:description`, the person's own description of the item.
  """
  def save(text, extra_tags \\ [], opts \\ []) do
    {content, tags} = parse(text)
    tags = Enum.uniq(Items.normalize_tags(tags) ++ Items.normalize_tags(extra_tags))

    cond do
      content == "" -> {:error, :empty}
      url?(content) -> Items.create_link(content, tags, description: opts[:description])
      true -> Items.create_note(content, tags, description: opts[:description])
    end
  end

  @doc """
  Saves `text` from the paste window exactly as it is: spaces, tabs and blank
  lines are kept, and a trailing `#word` stays text rather than becoming a tag.
  A lone link is still saved as a link.
  """
  def save_verbatim(text, tags \\ []) do
    # Browsers may submit textarea line breaks as CRLF
    text = String.replace(text, "\r\n", "\n")

    cond do
      String.trim(text) == "" -> {:error, :empty}
      text |> String.trim() |> url?() -> Items.create_link(text, tags)
      true -> Items.create_note(text, tags, verbatim: true)
    end
  end

  @doc """
  Splits trailing `#tags` off text: `"https://x.com #read #later"` becomes
  `{"https://x.com", ["#read", "#later"]}`.
  """
  def parse(text) do
    text = String.trim(text)

    case Regex.run(~r/^(.*?)((?:(?:^|\s+)#[\p{L}\p{N}_\-\/]+)+)$/su, text) do
      [_, content, tag_part] ->
        {String.trim(content), String.split(tag_part, ~r/\s+/u, trim: true)}

      nil ->
        {text, []}
    end
  end

  # Endings that make "name.ext" a filename rather than a domain.
  @file_extensions ~w(txt md pdf doc docx xls xlsx ppt pptx csv json xml html htm js ts ex exs
                      py rb go rs c h cpp java png jpg jpeg gif webp svg mp3 mp4 mov mkv zip tar gz
                      log yml yaml toml ini sh exe dll)

  @doc """
  A link is "http(s)://…", "www.…", or one word shaped like a domain
  ("news.ycombinator.com", "example.com/path").
  """
  def url?(text) do
    cond do
      String.match?(text, ~r{^(https?://|www\.)\S+$}i) ->
        true

      match = Regex.run(~r"^(?:[a-z0-9-]+\.)+([a-z]{2,24})(?::\d+)?(?:[/?#]\S*)?$"i, text) ->
        [_, tld] = match
        String.downcase(tld) not in @file_extensions

      true ->
        false
    end
  end
end
