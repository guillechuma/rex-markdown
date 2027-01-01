---
name: rex-markdown
description: Show a Markdown file as formatted text in a Rex pane beside the user. Use when you have written a report, plan, summary or other Markdown file for the user to read, or when they ask to see, open or preview a Markdown file, and you are running in a Rex terminal (REX_BLOCK is set).
---

# Show a Markdown file in Rex

Open the file beside your own pane, without taking the user's focus:

```sh
rex block new --focus=false -b "$REX_BLOCK" com.guillechuma.markdown.viewer \
  "$(jq -cn --arg path "$(realpath report.md)" '{path: $path}')"
```

The path must be absolute, or start with `~`. The command prints the ID of the
new pane.

- **Open a file once.** The pane updates by itself within about two seconds of
  each change, so keep editing the file and don't open it again. Run
  `rex block list` to see whether the pane is still open.
- **Open only what the user will want to read**, not every Markdown file you
  touch.
- **Leave the pane open** when you finish. The user closes it with `q`.
- If `REX_BLOCK` is not set, you are not in Rex: give the file's path instead.
- If Rex says the block flavor is unknown, the viewer isn't installed on that
  machine. Say so, and give the path.

The user can press `/` to search, `]` and `[` to move between sections, and
`tab` then `enter` to follow links. Links to other Markdown files open in the
same pane, so relative links between your files work.
