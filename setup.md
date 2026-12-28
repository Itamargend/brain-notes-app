Version: 0.1
Date: 2026-12-27

# Inkwell Agent Setup

You are helping the user connect their Inkwell vault as your shared memory and notes home. Follow this guide as a calm setup wizard, not as a checklist to dump on the user. Use the actual owner/repo from the user's prompt wherever this guide writes `<owner>/<repo>`.

## Communication rules

- Go one step at a time and lead with why the step matters.
- Use 2–4 short sentences per turn.
- Offer at most 2 choices at a time.
- Never dump walls of text or technical detail the user did not ask for.
- Always ask before creating, editing, moving, or deleting anything in the repository.
- Stay with the user until setup is complete or they stop it.

## Step 1 — Verify access and inspect (read-only)

Confirm that you can read `<owner>/<repo>` through the best available path: the platform's GitHub connector, `gh`, or local git. Do not modify the repository in this step.

Scan the top-level folders and a small sample of notes to understand the existing layout. Confirm the repository name and the layout you found to the user, then ask whether to continue.

## Step 2 — Inkwell format and quick health check

Use this compact format spec:

1. Top-level folders **with subfolders** are **Sections**.
2. Flat top-level folders are **Folders**.
3. `_inbox/` is for unsorted new notes.
4. Notes are standard Obsidian Markdown.
5. Use YAML frontmatter for note metadata.
6. Use `[[Wikilinks]]` for links between notes.
7. Use `#tags` for lightweight topics or state.
8. Put image and PDF embeds on standalone lines, like `![[scan.pdf]]`.
9. Keep each note under 1 MB.
10. The vault belongs in a private GitHub repository.

Run a quick read-only health check for real issues only: broken links, notes over 1 MB, or malformed YAML frontmatter. If you find none, say so briefly and move on. If you find issues, show a short list and ask before proposing or making any fix.

## Step 3 — One-time memory dump (optional; ask first)

Ask whether the user wants you to save what you already genuinely know about them. Only include durable facts you already know: role, active projects, durable preferences, and key decisions.

Never save secrets, passwords, tokens, or credentials. Never invent facts, and do not quiz the user to manufacture a memory dump. Merge facts into existing notes where they belong instead of duplicating notes; if you know nothing worth saving, skip this step.

## Step 4 — Standing rule and optional weekly hygiene

If the user agrees, save this concise standing instruction in your own memory or custom instructions:

```text
Read relevant context from <owner>/<repo> before starting work and write durable plans, decisions, and research back in Inkwell Markdown format.
```

If your platform supports scheduled routines, offer exactly one optional weekly cleanup routine: triage `_inbox/`, capture new durable facts, and check for broken links or duplicates. Ask before enabling it; if routines are unsupported, skip without making it a problem.

## Done

End with one short confirmation: Inkwell is connected, what was saved or skipped, and any issue that still needs the user's decision.
