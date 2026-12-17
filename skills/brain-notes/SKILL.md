---
name: brain-notes
description: Write clean, conflict-safe Markdown notes and 1-tap deep links for Brain Notes (native iOS & macOS GitHub-backed Markdown app). Use whenever authoring, updating, linking to, or summarizing notes inside a user's Brain Notes repository.
---

# Brain Notes — Agent Authoring & Linking Skill

Brain Notes is a native Apple Notes–style editor for iPhone and Mac backed directly by the user's private GitHub Markdown repository. Follow these conventions so every note you write renders cleanly, merges without conflicts, and opens in one tap from chat apps.

## 1. Zero-Knowledge 1-Tap Note Links (Universal Links)

Whenever you reference or summarize a note in a chat message (Claude Duet, Slack, WhatsApp, email, or reminders), link to it with Brain Notes' zero-knowledge Universal Link format:

```text
https://brain-notes-app.vercel.app/open#<repo-relative-path-without-.md>
```

### Exact formatting rules
- **Always use `#` (URL fragment)**, never `/page/` or `?query` — browsers never transmit the fragment over the network, keeping note titles and folder paths private.
- **Drop the `.md` extension** and omit any leading or trailing `/`.
- **Percent-encode each path segment individually** (`encodeURIComponent` per segment, keeping `/` separators literal). Hebrew and spaces are supported when segment-encoded.
- **Never emit** `..`, `.`, `//`, `%2F`, query parameters (`?`), or links to hidden paths.
- **Custom scheme fallback** (only when an app supports custom schemes natively, e.g. Apple Notes): `brainnotes://page/<same-encoded-path>`.

### Examples
- `people/alex-rivera.md` → `https://brain-notes-app.vercel.app/open#people/alex-rivera`
- `projects/2026/launch-plan.md` → `https://brain-notes-app.vercel.app/open#projects/2026/launch-plan`
- `ideas/רעיונות-חדשים.md` → `https://brain-notes-app.vercel.app/open#ideas/%D7%A8%D7%A2%D7%99%D7%95%D7%A0%D7%95%D7%AA-%D7%97%D7%93%D7%A9%D7%99%D7%9D`

## 2. Brain Notes Markdown Flavor

Keep files pure UTF-8 Markdown — avoid proprietary callouts, raw HTML layout divs, or plugin syntax that renders as clutter.

- **Document title:** Start the note with `# Title` on line 1 (stays expanded as the document title).
- **Collapsible sections:** Use standard ATX `## Section` and `### Subsection` headings. Brain Notes renders native disclosure chevrons on every section heading (`##`–`######`) and uses heading structure for clean 3-way Git merges.
- **Pinning:** Put `pinned: true` in optional top YAML frontmatter (`---\npinned: true\n---`) to pin a note to the top of its folder. Frontmatter stays hidden in the editor.
- **Checklists & lists:** Use `- [ ]` / `- [x]` for interactive checkboxes, `- ` for bullets, `+ ` for dashed lists, and `1. ` for numbered lists (2-space indentation for nested items).
- **Highlights:** Use `==text==` (mint) or `<mark data-color="mint|purple|pink|orange|amber">text</mark>`.
- **Underline & inline:** Use `<u>text</u>`, `**bold**`, `*italic*`, `~~strikethrough~~`, and `` `code` ``.
- **Tables:** Use standard GFM pipe tables (`| Col A | Col B |`). Brain Notes renders them as native interactive grids.
- **Wiki-links & Backlinks:** Use `[[path/or-note-name]]` or `[[path/or-note-name|Display Label]]` to connect entities. Brain Notes indexes `[[wikilinks]]` automatically and surfaces them in each target note's collapsible **Linked Mentions** footer.

## 3. Hidden & System Paths (Never Link or Clutter)

Brain Notes intentionally hides system and non-note paths from the UI and deep links:
- `.git/`, any dotfile or dotfolder (`.obsidian/`, `.DS_Store`, etc.)
- `private/`, `_capture/`, `_trash/`, `_templates/`
- `*/_folder.md` (empty-folder sync placeholders — never edit or delete these unless removing the folder)

Use `_inbox/` for quick unsorted captures that the user will review later.

## 4. Merge Hygiene for Agent Edits

Because the user may edit the same note offline on iPhone or Mac while an agent runs:
- Prefer **appending** under an explicit `##` section heading rather than rewriting unrelated paragraphs.
- Keep YAML frontmatter keys minimal and preserve any existing frontmatter fields (especially `pinned: true`).
- Never strip user checkmarks (`- [x]`) or rewrite timestamps inside sections you did not author.
