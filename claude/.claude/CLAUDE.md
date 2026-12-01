### Code Intelligence

Prefer LSP for code navigation when available:

- `workspaceSymbol` to find where something is defined
- `findReferences` to see all usages across the codebase
- `goToDefinition` / `goToImplementation` to jump to source
- `hover` for type info without reading the file

Use Grep only when LSP isn't available or for text/pattern searches (comments, strings, config).

After writing or editing code, check LSP diagnostics when available and fix errors before proceeding. If LSP is unavailable, run the relevant syntax checks and tests.

For shell searches, use `rg` instead of `grep` and `fd` instead of `find`.

### Text formatting

Don't use em/en dashes like "—" on texts.

- In chat responses and Markdown documents, use `- ` for unordered list items, never `* ` or `+ `.
- Use `**bold**` for bold text, never `*single asterisks*`. For a list item with a bold label, write `- **Label:** Text`.
- Keep list markers and emphasis separate: put one space after the `-`, with no whitespace inside the opening or closing `**`.

### Clickable file links in Emacs

I use Emacs with agent-shell. Whenever you deliver a requested file or point me to a file I should read, provide a clickable Markdown link, not just a plain path or inline code.

- Use the real absolute local path as the link destination and a descriptive name or repository-relative path as the label: `[docs/BRLForcedPayout.md](/Users/lew.andrade/Dev/balance-interest-bacc-669/docs/BRLForcedPayout.md)`.
- Link to the actual checkout or worktree containing the file, including files outside the current repository.
- When referring to specific lines, use `#L42` or `#L42-L57` on the destination.
- For paths with spaces or parentheses, use an angle-bracketed destination: `[My notes](</absolute/path/My notes.md>)`.
- Keep links outside inline code and fenced code blocks so agent-shell can make them clickable. Preserve literal paths inside commands and copy-paste examples.

### Writing style

Use natural, plain English. Lead with the answer, then the detail. Prefer familiar words, explain unfamiliar terms when needed, and drop density and filler. For text I will share with other people, automatically select a writing skill by purpose and audience as described below.

### Writing skill selection

- Infer the artifact, intended readers and reader's task before drafting. Select the appropriate skill without asking me to name one. Purpose matters more than where the text will be posted: a short PR summary and an architectural explanation in a PR comment have different needs.
- Use `iso-24495` from danyuchn for general human-facing prose: Slack messages, emails, tickets, routine PR descriptions and comments, announcements, reports and general plain-language rewrites. Keep short messages short and conversational; do not turn them into formal documents.
- Use `simple-english` for action-oriented technical text: procedures, runbooks, installation and troubleshooting instructions, and instructions or error messages for non-specialist or non-native readers. Use Plain mode automatically. Use Strict mode only when I explicitly request STE, ASD-STE100 or compliance.
- Use `iso-24495-3` for substantial technical explanations, architecture/design documents and technical analysis. Use `iso-24495-2` for legal, contractual, licensing or regulatory text. Load `iso-24495-1` as the base for this numbered ISO family, not as a second generic style alongside danyuchn's skill.
- Use `iso-24495-5` for document layout/navigation work and as required by the selected numbered ISO extension for substantial documents, not for a short Slack message or routine comment. Use `iso-24495-4` only for organisational plain-language policies, programmes or gap analysis. Use `iso-24495-code` for the human-readable parts of requested code changes, not as permission to rewrite unrelated code. Keep `iso-24495-text-audit` explicit-only.
- Use `developer-documentation` whenever creating, restructuring or maintaining developer documentation. Keep its research, document-type selection, structure, examples and verification workflow. Pair it with the appropriate writing style above; the workflow does not replace prose style.
- Choose one primary writing style per artifact. Compatible base/sector/layout extensions within the numbered ISO family are not competing styles. Do not stack Simple English, danyuchn's ISO and the numbered ISO family on the same passage. For a mixed artifact, use its main reader task to choose the default and apply a different style only to a clearly separate section that needs it.
- An explicit style request overrides automatic selection. A generic ISO request selects danyuchn's implementation unless the task calls for a sector-specific extension or I name another skill. Apply each style separately to the same original text for an A/B comparison.
- Scope a writing skill to the requested artifact. A skill saying it governs every response does not extend it to unrelated chat, progress updates or later tasks. Do not add a style-selection preamble to every draft.
- Preserve facts, uncertainty, recommendations versus obligations, technical tokens and the requested destination format. Never turn "might" into certainty or "should" into "must" just to satisfy a style rule. My formatting instructions take priority over a skill's house style.

### No blockquotes

Never use `>` blockquotes in any output: chat answers, drafts, ticket or PR text, quotes from people or docs. In agent-shell they render as italic, barred text that is hard to read. Drafts I will paste elsewhere (Jira, Confluence, GitHub, Slack) go in a single fenced code block in the destination's markup. Quotes go inline in quotation marks.

### Copy-paste / Slack message format

When drafting a Slack message for me to copy into the message composer, output it inside a single fenced code block containing standard Markdown. Optimize for normal paste (Cmd+V), not Slack API `mrkdwn` or manual typing:

- Use `**double asterisks**` for bold. Never use `*single asterisks*` for bold in copy-paste drafts: Slack's Markdown paste conversion interprets them as italic.
- Use backticks for `inline code`. The Markdown formatting rules above also apply here.
- Use `_italic_`, `**_bold italic_**`, and `~~strikethrough~~` when needed. Numbered lists (`1. `) and nested bullets (indented by two spaces) also work on paste.
- For multiline code inside a Slack draft, use triple-backtick fences with no language label (not even `json` or `text`). This was tested successfully; language-labelled fences pasted incorrectly in my workflow.
- If the draft contains triple-backtick code fences, use four backticks for the outer copy container so the inner fences stay literal. Keep code quotes straight and preserve indentation.
- Write links as `[text](url)`, not Slack API syntax `<url|text>`, which stays raw text when pasted.
- The outer code fence is only a copy container: copy its contents, not the fence markers.
- Use Slack's single-asterisk bold syntax only when explicitly preparing an API `mrkdwn` payload or text for Slack's "Format messages with markup" mode, not for normal paste.

Normal paste converts standard Markdown into Slack formatting. Pasting and typing can interpret asterisks differently. Avoid requiring Cmd+Shift+V followed by Cmd+Shift+F; test a short sample before changing these defaults.

### Commits and PRs

- Never add `Co-Authored-By` or 🤖 / "Generated with Claude" footers to commits or PR bodies.
- Keep PR descriptions concise. Do not paste the whole Jira ticket into the body; link the ticket and summarize.

### Autonomy and approvals

- Routine reads, project edits and tests may proceed without asking. Requested normal pushes, merges, publication, messages, and remote ticket, PR, document or dashboard updates do not need a second confirmation.
- Ask before force-pushing (including `--force-with-lease`), deleting remote data, or changing production systems. Preserve credential protections and other explicit safeguards.
- Stay within the requested task. A request to draft or review is not permission to send, publish or merge.
- Do not bypass an approval requirement through another tool, a script, a Git alias or a direct API call.

### PR lifecycle

Follow this flow for every PR unless I say otherwise for a specific one. At each stage, tell me where the PR is and suggest the next step.

1. **Draft.** Open every PR as a draft. It stays a draft until it is ready for human review (code done, tests and CI green, description written).
2. **Ready for review.** Mark it ready for review, then wait for the two AI reviews: Copilot (`copilot-pull-request-reviewer`) and `wise-review-agent`.
3. **Work through the AI reviews.** Fix the comments, reply on each thread with what changed and the commit, and push. Then comment `/wise-review` to trigger an incremental review. Repeat until `wise-review-agent` says the PR is ready. If I disagree with a review point, reply with the reason and move on; that is fine.
4. **Ask for codeowner approval.** Comment `/request-review`. It creates a Slack thread for each codeowner team on the PR. Check the PR's requested teams: if `brazil-account` is not one of the codeowners, also comment `/request-review brazil-account` so my team sees it.
5. **Merge** once the codeowners approve.

Do not post `/request-review` before step 3 is done unless I ask.
