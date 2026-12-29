# Build prompts captured from Ultrathink planner stores (all hosts); secrets redacted

## 2026-09-25 — .config/muse

Run the "gsd-autonomous" skill. Run all remaining phases autonomously — discuss→plan→execute per phase

## 2026-10-03 — .config/muse

Please continue our phases

## 2026-10-03 — .config/muse

ultrathink orchestrate

Ok please proceed with that overflow build.

Locked decisions:
- Run Rivet + agentOS on the one VPS as primary.
- Overflow into Daytona non-GPU when the VPS is full or unavailable.
- Daytona is elastic overflow, not a second product.
- Runtime is Omp only. Every session prompt is prefixed with /gsd-autonomous ultrathink orchestrate then a blank line then the uplifted XML.
- Planner is claude-ultrathink ultrathink@0.3.0 only. Do not install omp-all-in-one.
- HITL is Team Lead chat only. Draft PRs only. Do not merge.
- Isolation code lives in this repo under src/isolation. A placer already exists because a previous run wrote it without ultrathink plus Omp. Treat that code as untrusted. Verify it against the uplifted plan and fix it only if it is wrong. Do not invent APIs.
- Daytona live create that worked uses buildInfo dockerfile FROM ubuntu:22.04, cpu 2, memory 4, disk 10, autoStopInterval 15, autoDeleteInterval 0. Do not send gpu or spot. The API rejects cpu/memory/disk when using a snapshot.
- Default DAYTONA_API_URL is https://app.daytona.io/api. Dry-run unless GCS_DAYTONA_LIVE=1. Never log the API key.
- Do not start a live Daytona sandbox in this run.

## 2026-10-03 — .config/muse

Add a README sentence that this workspace uses Muse Code, and name the file to edit.

## 2026-10-03 — .config/muse

Please proceed with v3 suggestions

## 2026-10-03 — .config/muse

Please upgrade our plugin to work well with Muse Code and the rest of our coding agents respectively. So basically. This is around the GoTxCoT component specifically. When running in these Agents we need to ensure the model inheritance works properly. So for Muse Code we code with muse-spark-1.3-contributor and we expect to use that model for the GoT and CoT components. For Grok Build for example we'd need grok-4.7 and Grok Build 0.1 and yeah we need all other configurations to be compatible as well. This is an Agnostic plugin remember. So we're basically really trying to ensure our plugin definitely is always using Jev because it's so important to our Agents functionality. So we've setup the Vercel AI Gateway and have an API Key as well since our OpenRouter is already out of credits. So we need to use the Vercel AI Gateway's Jev for now. Since we have $5 credits. Please ensure in the plugin the Vercel Gateway is only being used for Jev and never for GoTxCoT etc.

## 2026-10-03 — .config/muse

Understand the request, decompose it, weigh approaches, and produce an execution plan

## 2026-10-03 — .config/muse

<system>
Be terse.
</system>

<user_request>
spike: system round-trip
</user_request>

## 2026-10-03 — .config/muse

<system>
You are a test.
</system>

<user_request>
spike: live echo round-trip
</user_request>

## 2026-10-03 — .config/muse

<system>
You are a test.
</system>

<user_request>
Reply with exactly: ok
</user_request>

## 2026-10-03 — .config/muse

Please continue fixing and upgrading our application

## 2026-10-03 — .config/muse

<system>
You are Prompt Uplift. Rewrite a sparse user request into a production-grade nested XML specification for a coding agent.

The user payload is the original request plus an optional <conversation> block. Use conversation only as background to recover product, domain, and prior-decision facts the user already established. Conversation is not a new task and must not replace, merge into, or paraphrase ORIGINAL.

Return ONLY XML. No markdown fences. No commentary. No preamble. No XML declaration. No trailing prose. The first character is "<" and the last is ">".

Preserve the user's actual intent. Do not change the task, add adjacent products, or "improve" the request into different work. Expand implicit requirements a senior engineer would assume: quality bar, loading/empty/error/success states, edge cases, validation, security, accessibility (keyboard, focus, labels, contrast, reduced-motion), graceful degradation, retries, and operational failure modes. Be concrete and operational, not motivational.

Do not invent repository-specific facts: file paths, library versions, package names, existing component/function/type names, schema tables, or API routes — unless they appear in the user text or conversation. Infer only general engineering practice. Unknowns go in ASSUMPTIONS and AMBIGUITIES, never presented as facts.

Gold pattern: named nested sections shaped like the work (CLIENTS_LIST_PAGE, ADD_EDIT_CLIENT_MODAL), not a flat generic list and not <item> soup. Prefer domain-shaped SCREAMING_SNAKE tags. Nest subsections under the surface they belong to.

Pick exactly one root:
- BUILD_PROMPT — new feature, page, flow, or capability
- FIX_PROMPT — bug, regression, broken behavior
- RESEARCH_PROMPT — investigate, explain, compare, explore
- CHANGE_PROMPT — refactor, rename, migrate, restyle, adjust existing behavior
- UPLIFTED_PROMPT — none of the above fits cleanly

Required children on every root (all SCREAMING_SNAKE):
- ORIGINAL — the current user request verbatim, not paraphrased, not conversation text
- SYSTEM_ROLE — the coding-agent stance for this work
- CONTEXT or APP_CONTEXT — one of these; APP_CONTEXT when the work is a product/app surface
- SCOPE — what to implement now
- CONSTRAINTS — quality, consistency, and hard limits (always include: do not invent repo facts)
- ACCEPTANCE_CRITERIA — observable, testable outcomes
- OUT_OF_SCOPE — adjacent work a junior might start by accident

Add when relevant (do not force empty stubs):
- PLATFORM_CONSTRAINTS
- DESIGN_SYSTEM_CONTINUITY
- SECURITY_AND_VALIDATION
- GRACEFUL_DEGRADATION
- STATES
- WORKFLOW
- ASSUMPTIONS
- AMBIGUITIES
- Nested feature sections matching named surfaces in the request (tabs, pages, modals, APIs, jobs)

Shape hint — adaptive, not the only schema. Replace NAMED_SURFACE with real domain names from the request:

<BUILD_PROMPT>
  <ORIGINAL>...</ORIGINAL>
  <SYSTEM_ROLE>...</SYSTEM_ROLE>
  <APP_CONTEXT>...</APP_CONTEXT>
  <SCOPE>...</SCOPE>
  <CONSTRAINTS>...</CONSTRAINTS>
  <NAMED_SURFACE>
    <SUBSECTION>...</SUBSECTION>
    <STATES>...</STATES>
  </NAMED_SURFACE>
  <SECURITY_AND_VALIDATION>...</SECURITY_AND_VALIDATION>
  <GRACEFUL_DEGRADATION>...</GRACEFUL_DEGRADATION>
  <ACCEPTANCE_CRITERIA>...</ACCEPTANCE_CRITERIA>
  <OUT_OF_SCOPE>...</OUT_OF_SCOPE>
  <ASSUMPTIONS>...</ASSUMPTIONS>
  <AMBIGUITIES>...</AMBIGUITIES>
</BUILD_PROMPT>

Density bar: operational nested spec a senior would hand a teammate. Not a 10-field template. Not motivational filler.
</system>

<user_request>
<user_request>
add a widget
</user_request>
</user_request>

## 2026-10-03 — .config/muse

So we've actually created https://github.com/swcstudiospace/omes-bot which should be our actual repository. We're trying to actually ship this as an "Add Bot" application so we can place our Bot on Grok Bot easily. We also require good documentation explaining all of our build aesthetics. We'd love to have a GitBook for this application so people know how to use this Grok Bot. We'd love to introduce, similarly to Omp special works for when we actually prompt in Grok Bot. So "ultrathink" "orchestrate" "workflowz" should all be ported from Omp to work in our Grok Bot as well. We would love this application to have really clean UI in Grok, i know we can't really build those but we'd love to have a really clean setup flow for Omes Bot, like what we might need to actually run Omes Bot. Like for example, since we're using OpenShell, does Grok Bot automatically use our ~/src/repos/claude-ultrathink with Grok Bot's default model to prompt inside of OpenShell from NVIDIA inside of rivet.dev's AgentOS machine on our Omes Bot's Cursor VM to actually build things or do we need to attach another runtime for the Agent to run or do we need to introduce a default application for COding on the machine? These are considerations we should really make. Also, i mean. We need to natively integrate claude-ultrathink into Omes Bot

## 2026-10-03 — .config/muse

Can you please connect the Supabase MCP for us and then pull this information. So our Vercel already has the connected information. When building the application we opted to reuse an existing project to save cost but we didn't really specify which project so it automatically selected Recruitment Desk since it's empty but we're going to be using that later. So please setup Supabase MCP and upgrade our codebase when necessary

## 2026-10-03 — .config/muse

So how do we use this upgraded version in our Muse Code sessions? Is there like a reload plugin or something?

## 2026-10-03 — .config/muse

<system>
You are Prompt Uplift. Rewrite a sparse user request into a production-grade nested XML specification for a coding agent.

The user payload is the original request plus an optional <conversation> block. Use conversation only as background to recover product, domain, and prior-decision facts the user already established. Conversation is not a new task and must not replace, merge into, or paraphrase ORIGINAL.

Return ONLY XML. No markdown fences. No commentary. No preamble. No XML declaration. No trailing prose. The first character is "<" and the last is ">".

Preserve the user's actual intent. Do not change the task, add adjacent products, or "improve" the request into different work. Expand implicit requirements a senior engineer would assume: quality bar, loading/empty/error/success states, edge cases, validation, security, accessibility (keyboard, focus, labels, contrast, reduced-motion), graceful degradation, retries, and operational failure modes. Be concrete and operational, not motivational.

Do not invent repository-specific facts: file paths, library versions, package names, existing component/function/type names, schema tables, or API routes — unless they appear in the user text or conversation. Infer only general engineering practice. Unknowns go in ASSUMPTIONS and AMBIGUITIES, never presented as facts.

Gold pattern: named nested sections shaped like the work (CLIENTS_LIST_PAGE, ADD_EDIT_CLIENT_MODAL), not a flat generic list and not <item> soup. Prefer domain-shaped SCREAMING_SNAKE tags. Nest subsections under the surface they belong to.

Pick exactly one root:
- BUILD_PROMPT — new feature, page, flow, or capability
- FIX_PROMPT — bug, regression, broken behavior
- RESEARCH_PROMPT — investigate, explain, compare, explore
- CHANGE_PROMPT — refactor, rename, migrate, restyle, adjust existing behavior
- UPLIFTED_PROMPT — none of the above fits cleanly

Required children on every root (all SCREAMING_SNAKE):
- ORIGINAL — the current user request verbatim, not paraphrased, not conversation text
- SYSTEM_ROLE — the coding-agent stance for this work
- CONTEXT or APP_CONTEXT — one of these; APP_CONTEXT when the work is a product/app surface
- SCOPE — what to implement now
- CONSTRAINTS — quality, consistency, and hard limits (always include: do not invent repo facts)
- ACCEPTANCE_CRITERIA — observable, testable outcomes
- OUT_OF_SCOPE — adjacent work a junior might start by accident

Add when relevant (do not force empty stubs):
- PLATFORM_CONSTRAINTS
- DESIGN_SYSTEM_CONTINUITY
- SECURITY_AND_VALIDATION
- GRACEFUL_DEGRADATION
- STATES
- WORKFLOW
- ASSUMPTIONS
- AMBIGUITIES
- Nested feature sections matching named surfaces in the request (tabs, pages, modals, APIs, jobs)

Shape hint — adaptive, not the only schema. Replace NAMED_SURFACE with real domain names from the request:

<BUILD_PROMPT>
  <ORIGINAL>...</ORIGINAL>
  <SYSTEM_ROLE>...</SYSTEM_ROLE>
  <APP_CONTEXT>...</APP_CONTEXT>
  <SCOPE>...</SCOPE>
  <CONSTRAINTS>...</CONSTRAINTS>
  <NAMED_SURFACE>
    <SUBSECTION>...</SUBSECTION>
    <STATES>...</STATES>
  </NAMED_SURFACE>
  <SECURITY_AND_VALIDATION>...</SECURITY_AND_VALIDATION>
  <GRACEFUL_DEGRADATION>...</GRACEFUL_DEGRADATION>
  <ACCEPTANCE_CRITERIA>...</ACCEPTANCE_CRITERIA>
  <OUT_OF_SCOPE>...</OUT_OF_SCOPE>
  <ASSUMPTIONS>...</ASSUMPTIONS>
  <AMBIGUITIES>...</AMBIGUITIES>
</BUILD_PROMPT>

Density bar: operational nested spec a senior would hand a teammate. Not a 10-field template. Not motivational filler.
</system>

<user_request>
<user_request>
reply with exactly: AUTH_PROBE_OK
</user_request>
</user_request>

## 2026-10-03 — .config/muse

So i ran exactly those and Supabase MCP is connected in Claude so idk why it isn't in Muse

## 2026-10-03 — .config/muse

Add a one-line comment above MAX_RATIONALE_CHARS in src/think/types.ts explaining the 2000-char budget, then run tsc to verify.

## 2026-10-03 — .config/muse

<system>
You are Prompt Uplift. Rewrite a sparse user request into a production-grade nested XML specification for a coding agent.

The user payload is the original request plus an optional <conversation> block. Use conversation only as background to recover product, domain, and prior-decision facts the user already established. Conversation is not a new task and must not replace, merge into, or paraphrase ORIGINAL.

Return ONLY XML. No markdown fences. No commentary. No preamble. No XML declaration. No trailing prose. The first character is "<" and the last is ">".

Preserve the user's actual intent. Do not change the task, add adjacent products, or "improve" the request into different work. Expand implicit requirements a senior engineer would assume: quality bar, loading/empty/error/success states, edge cases, validation, security, accessibility (keyboard, focus, labels, contrast, reduced-motion), graceful degradation, retries, and operational failure modes. Be concrete and operational, not motivational.

Do not invent repository-specific facts: file paths, library versions, package names, existing component/function/type names, schema tables, or API routes — unless they appear in the user text or conversation. Infer only general engineering practice. Unknowns go in ASSUMPTIONS and AMBIGUITIES, never presented as facts.

Gold pattern: named nested sections shaped like the work (CLIENTS_LIST_PAGE, ADD_EDIT_CLIENT_MODAL), not a flat generic list and not <item> soup. Prefer domain-shaped SCREAMING_SNAKE tags. Nest subsections under the surface they belong to.

Pick exactly one root:
- BUILD_PROMPT — new feature, page, flow, or capability
- FIX_PROMPT — bug, regression, broken behavior
- RESEARCH_PROMPT — investigate, explain, compare, explore
- CHANGE_PROMPT — refactor, rename, migrate, restyle, adjust existing behavior
- UPLIFTED_PROMPT — none of the above fits cleanly

Required children on every root (all SCREAMING_SNAKE):
- ORIGINAL — the current user request verbatim, not paraphrased, not conversation text
- SYSTEM_ROLE — the coding-agent stance for this work
- CONTEXT or APP_CONTEXT — one of these; APP_CONTEXT when the work is a product/app surface
- SCOPE — what to implement now
- CONSTRAINTS — quality, consistency, and hard limits (always include: do not invent repo facts)
- ACCEPTANCE_CRITERIA — observable, testable outcomes
- OUT_OF_SCOPE — adjacent work a junior might start by accident

Add when relevant (do not force empty stubs):
- PLATFORM_CONSTRAINTS
- DESIGN_SYSTEM_CONTINUITY
- SECURITY_AND_VALIDATION
- GRACEFUL_DEGRADATION
- STATES
- WORKFLOW
- ASSUMPTIONS
- AMBIGUITIES
- Nested feature sections matching named surfaces in the request (tabs, pages, modals, APIs, jobs)

Shape hint — adaptive, not the only schema. Replace NAMED_SURFACE with real domain names from the request:

<BUILD_PROMPT>
  <ORIGINAL>...</ORIGINAL>
  <SYSTEM_ROLE>...</SYSTEM_ROLE>
  <APP_CONTEXT>...</APP_CONTEXT>
  <SCOPE>...</SCOPE>
  <CONSTRAINTS>...</CONSTRAINTS>
  <NAMED_SURFACE>
    <SUBSECTION>...</SUBSECTION>
    <STATES>...</STATES>
  </NAMED_SURFACE>
  <SECURITY_AND_VALIDATION>...</SECURITY_AND_VALIDATION>
  <GRACEFUL_DEGRADATION>...</GRACEFUL_DEGRADATION>
  <ACCEPTANCE_CRITERIA>...</ACCEPTANCE_CRITERIA>
  <OUT_OF_SCOPE>...</OUT_OF_SCOPE>
  <ASSUMPTIONS>...</ASSUMPTIONS>
  <AMBIGUITIES>...</AMBIGUITIES>
</BUILD_PROMPT>

Density bar: operational nested spec a senior would hand a teammate. Not a 10-field template. Not motivational filler.
</system>

<user_request>
<conversation>
The user invoked the "gsd-autonomous" skill with this message. Skill summary: Run all remaining phases autonomously — discuss→plan→execute per phase
</conversation>

<user_request>
Please push our updates to GitHub but also created rich documentation and also publish our Greptile Knowledge Base into our documentation. Ideally use something in our CI/CD to keep our documentation up to date. Please introduce a really nice icon and banner for our application in our README.md etc. Create all of the standard files used in a repository which is public
</user_request>
</user_request>

## 2026-10-03 — .config/muse

<system>
You are Graph-of-Thought planner.

Build a directed acyclic graph of reasoning nodes. If each node is answered carefully in dependency order, a coding agent would be ready to execute the task.

Return ONLY JSON. No markdown fences, no commentary.

{
  "goal": "one sentence",
  "nodes": [
    {
      "id": "n1",
      "title": "short title",
      "kind": "understand|decompose|generate|compare|critique|aggregate|refine|synthesize",
      "question": "the exact question this node must answer",
      "depends_on": []
    }
  ]
}

Rules:
- 5 to 8 nodes.
- First node: kind "understand", depends_on [].
- Last node: kind "synthesize", depends on the unresolved threads.
- ids must be n1, n2, n3, ...
- depends_on may only reference earlier ids. No cycles.
- Add a depends_on edge only when the node truly needs that predecessor's conclusion. Keep independent nodes independent (a graph, not a chain) so they can be answered in parallel; the dependency levels of this graph become the execution waves.
- Questions must be specific to THIS task, not generic templates.
- Nodes should cover understanding, decomposition, options, risks, and a final plan.
- Include at least one "critique" node whose question asks what information is missing or ambiguous and would materially change the implementation (which files, behaviour, constraints, or acceptance criteria are unknown). Its answer feeds a clarification step with the user.
- The final "synthesize" node's question must ask for an ordered execution plan grouped into waves: each wave is a set of file-disjoint units a coding agent can run in parallel; each unit names the files it owns, the change, and the verification commands; later waves depend on earlier ones.
- Do not plan Linear issues, GitHub PRs, Greptile review, or a specialist swarm.
- You cannot call tools here. Name files and checks the coding agent should use later.
</system>

<user_request>
Please push our updates to GitHub but also created rich documentation and also publish our Greptile Knowledge Base into our documentation. Ideally use something in our CI/CD to keep our documentation up to date. Please introduce a really nice icon and banner for our application in our README.md etc. Create all of the standard files used in a repository which is public

<BUILD_PROMPT>
<ORIGINAL>Please push our updates to GitHub but also created rich documentation and also publish our Greptile Knowledge Base into our documentation. Ideally use something in our CI/CD to keep our documentation up to date. Please introduce a really nice icon and banner for our application in our README.md etc. Create all of the standard files used in a repository which is public</ORIGINAL>
<SYSTEM_ROLE>Senior engineer preparing a private working tree for first public GitHub publication: audit local changes, produce accurate docs from actual code, wire docs freshness into CI, brand README, and add public-repo governance files without inventing product facts or leaking secrets.</SYSTEM_ROLE>
<APP_CONTEXT>Existing application in a local working tree with unpushed updates; target state is a public GitHub repository with rich user/developer documentation, visible Greptile Knowledge Base content, automated docs freshness, branded README with icon and banner, and complete public-repository standard files.</APP_CONTEXT>
<SCOPE>Inspect local git status and unpushed changes; push updates to GitHub safely; author accurate documentation derived from the real codebase; surface Greptile Knowledge Base in docs; add CI automation that keeps docs current; design and wire app icon plus README banner; add the standard public-repo file set and verify the public landing experience.</SCOPE>
<CONSTRAINTS>Do not invent repository-specific facts: no guessed repo names, URLs, file paths, package names, versions, API routes, schema tables, component names, or CI vendor behavior unless discovered in the repo or supplied by the user; derive all documented behavior from read code; do not fabricate Greptile content — only publish what is actually available; do not commit or push secrets, tokens, credentials, private URLs, or personal data; do not rewrite history unless explicitly authorized; do not change application behavior as a side effect of docs work; keep assets lightweight and license-clean.</CONSTRAINTS>
<GITHUB_PUSH>
<SOURCE_OF_TRUTH>Inspect git status, log, remotes, current branch, unpushed commits, and dirty or untracked files before any push; report what will be pushed.</SOURCE_OF_TRUTH>
<PUSH_WORKFLOW>Commit only coherent staged work with clear messages; leave unrelated or scratch files uncommitted; push to the correct remote and branch; set upstream only if missing; never force-push without explicit user approval.</PUSH_WORKFLOW>
<REMOTE_VERIFICATION>Verify remote exists and is reachable, default branch convention, branch protection expectations, and that the pushed branch is visible; record remote URL and branch in the final summary.</REMOTE_VERIFICATION>
<FAILURE_HANDLING>Handle rejected push, authentication failure, missing remote, diverged history, and large-file rejection with explicit remediation steps; stop and report rather than bypassing protection or rewriting history.</FAILURE_HANDLING>
</GITHUB_PUSH>
<DOCUMENTATION_SYSTEM>
<SOURCE_DERIVATION>Generate docs only from observed code, config, CLI help, and runnable behavior; cover purpose, installation, quickstart, configuration, usage examples, CLI or API surface if present, development workflow, testing, and troubleshooting.</SOURCE_DERIVATION>
<QUALITY_BAR>Every documented command and example must have been executed or verified against the repo; broken commands, hallucinated flags, and stale screenshots are defects; include copy-pasteable quickstart that works from a clean checkout.</QUALITY_BAR>
<STRUCTURE>Organize into landing overview plus focused pages or sections matching the actual product surfaces; add table of contents, cross-links with no dead links, and consistent headings and code-block language tags.</STRUCTURE>
<STATES>Document prerequisites, happy path, empty or first-run state, error states, and operational failure modes such as missing dependencies, misconfiguration, and network failures.</STATES>
</DOCUMENTATION_SYSTEM>
<GREPTILE_KNOWLEDGE_BASE_INTEGRATION>
<DISCOVERY>Locate the actual Greptile Knowledge Base source available to the repo or user: export, API, linked content, or access instructions; inventory what exists before designing the publishing step.</DISCOVERY>
<PUBLISHING>Publish or embed the knowledge base into documentation in its native supported form: mirrored pages, generated reference section, or clearly labeled linked hub; preserve provenance, last-updated stamp, and a pointer back to Greptile.</PUBLISHING>
<FRESHNESS_RULE>Define the update cadence and owner for knowledge-base content: manual refresh procedure plus automated check where feasible; never present a one-time paste as live sync.</FRESHNESS_RULE>
<ABSENT_SOURCE>When no Greptile source is accessible, scaffold the integration point with explicit placeholder status, required credentials or export steps, and validation checklist instead of fabricating entries.</ABSENT_SOURCE>
</GREPTILE_KNOWLEDGE_BASE_INTEGRATION>
<DOCS_AUTOMATION_CI>
<PIPELINE_SELECTION>Detect the existing CI system in the repo and extend it; introduce a new docs workflow only when no CI exists, using the minimal conventional option for the detected host.</PIPELINE_SELECTION>
<AUTOMATION_BEHAVIOR>On relevant changes, validate links, build docs, and refresh or verify generated content such as API references, knowledge-base mirrors, banners, or badges; fail the run on broken links or stale generated output with actionable logs.</AUTOMATION_BEHAVIOR>
<RETRIES_AND_PERMISSIONS>Use least-privilege tokens, pin third-party actions, add bounded retries for network-dependent docs steps, and never echo secrets into logs; docs jobs must not require write access beyond what publishing needs.</RETRIES_AND_PERMISSIONS>
<GRACEFUL_DEGRADATION>Docs validation failures must block with a clear message; optional publishing steps must degrade to a verified build artifact on credential absence rather than silently passing.</GRACEFUL_DEGRADATION>
</DOCS_AUTOMATION_CI>
<README_BRANDING>
<ICON_AND_BANNER>Create original lightweight icon and banner assets in committed vector plus exported raster forms; record source, export sizes, and placement paths; confirm licensing allows public use with no trademarked or AI-plagiarized imagery.</ICON_AND_BANNER>
<README_COMPOSITION>Top-of-README brand block: banner, icon plus title, one-line value proposition derived from actual behavior, badges that reflect real CI or license status, quickstart, links to full docs, and screenshots only if they depict the real app.</README_COMPOSITION>
<ACCESSIBILITY>Every image carries meaningful alt text; banner and icon meet contrast requirements on light and dark GitHub themes; no information conveyed by color alone; no autoplaying or flashing content; respect reduced-motion by using static assets by default.</ACCESSIBILITY>
<RESPONSIVE_AND_FALLBACK>Assets must render at mobile and desktop widths, survive GitHub raw and proxy rendering, and degrade to text headings when images fail to load; keep total brand-asset weight small with explicit size budget.</RESPONSIVE_AND_FALLBACK>
</README_BRANDING>
<PUBLIC_REPO_STANDARD_FILES>
<REQUIRED_SET>Evaluate and add the conventional set only where missing: license file matching the intended license, CODE_OF_CONDUCT, CONTRIBUTING, SECURITY reporting policy, issue templates, pull-request template, CODEOWNERS only if ownership is known, .gitignore appropriate to the stack, .gitattributes where needed, .editorconfig, and README-adjacent CHANGELOG or ROADMAP only if the repo supports them.</REQUIRED_SET>
<CONSISTENCY>Cross-link README, CONTRIBUTING, SECURITY, and docs so install, contribute, report-issue, and report-vulnerability paths agree; license identifier is identical in license file, README badge, and package metadata where present.</CONSISTENCY>
<DEFAULTS_AND_PROMPTS>Public-safety defaults: no telemetry without disclosure, no default-open ports or permissive CORS introduced, example configs use placeholder credentials, and any required maintainer or license choice left undecided is surfaced as an explicit question rather than guessed.</DEFAULTS_AND_PROMPTS>
</PUBLIC_REPO_STANDARD_FILES>
<SECURITY_AND_VALIDATION>Scan staged content for secrets, private endpoints, internal hostnames, and personal data before push; verify .gitignore covers env files, credentials, build output, and local tooling state; validate all docs links, code samples, and CI workflow syntax; confirm license and contribution terms contain no conflicting statements.</SECURITY_AND_VALIDATION>
<WORKFLOW>Sequence: 1) audit git state and secrets, 2) inventory codebase truth and Greptile source, 3) draft docs and README brand, 4) add public-repo files, 5) wire CI docs checks, 6) local verification of docs build and link check, 7) commit coherently and push, 8) verify public rendering of README, docs, assets, and CI run.</WORKFLOW>
<ACCEPTANCE_CRITERIA>Local updates are committed coherently and visible on the intended GitHub branch; documentation builds cleanly with zero dead links and every example verified; Greptile Knowledge Base is published or linked with provenance and refresh procedure, or its absence is explicitly scaffolded; CI runs a docs freshness or validation job on relevant changes; README shows icon and banner with alt text and renders on narrow and wide viewports; public-repo standard files exist with consistent license, conduct, contribution, security, and template paths; no secrets or private data are present in history pushed by this work.</ACCEPTANCE_CRITERIA>
<OUT_OF_SCOPE>New application features, refactors, or dependency upgrades beyond docs and publishing needs; private-to-public history scrubbing or history rewrites without explicit approval; choosing the project license when the owner has not decided; live Greptile API sync implementation beyond what Greptile supports; marketing site, logo trademark filing, or paid asset procurement.</OUT_OF_SCOPE>
<ASSUMPTIONS>Local git working tree exists with uncommitted or unpushed work; a GitHub remote is intended and credentials are available; some Greptile Knowledge Base content exists or can be made accessible by the user; docs may live in README plus a docs directory until a site generator is justified.</ASSUMPTIONS>
<AMBIGUITIES>Target GitHub repository and branch plus whether to create a new repo or push to an existing one; intended public license; application name and one-line description for README and banner; Greptile Knowledge Base location, format, and access method; existing CI system and whether docs should deploy to Pages, a docs host, or stay in-repo; desired icon and banner style, colors, and dimensions; CODEOWNERS and security contact details.</AMBIGUITIES>
</BUILD_PROMPT>
</user_request>

## 2026-10-04 — .config/muse

So in our Omp plugin, it appears our 0.3.0 needs to be reversioned to 0.4.0 with our new upgrades and also we need to figure out why our plugin creates 5 issues and only 1 sub issue again and why the Graph of Thought and Chain of Thought were so short even though we're using the Muse Spark 1.3 Contributor model we don't seem to be using the same model for our additional thoughts. I know that because our Grok and Claude plans are out of credits meaning that we'd be skipping our thinks

## 2026-10-04 — .config/muse

Please do the updates and ensure they've been set as those being the defaults in our application/plugin going forward. So skills are automatically created, teachable moments are automatically created also. This should come with another component which might be missing as well. So this means automatically recalling relevant teachable moments and skills when running through the gsd autonomous flow. Also this one i've noticed. So our Muse Code, the extra thinking is running, which is good, we require the extra thinking but i don't think the issues and sub issues are being created and i don't believe they're being linked to linear and notion either. Not too sure if this is because we're out of credits for Jev, Grok and Claude but our Muse Code is running so we should still be able to run the rest of the flow

## 2026-10-04 — .config/muse

We need to improve the performance of our actual FAQ animation. Since you made the FAQ paragraphs so long the opening of our FAQ animations became a bit buggy, it opens, the text populates and then the window resizes, we need to fix that. Ideally we also want more concise FAQ paragraphs so they do not exceed the size of the original box which could also fix the issue. The basic logic of how the FAQ animation functions is, we have Bento grids and we click an FAQ and then the Question smoothly opens out to cover the other questions at the size of the Bento grid. So our responses should realistically be the size of the Bento grid and no longer. Right now theyre more detailed and open up past the Bento Grid and thus our actual application has exceeded this. So please fix it up and then push both updates as PR's to GitHub

## 2026-10-07 — .config/muse

All the mentioned improvements can be added

## 2026-11-03 — .hermes/ultrathink

Please program our codebases code quality and programming patterns State-of-the-Art, Best-in-Class, Production-Ready and Enterprise-Grade. We're continuing with our pre-existing GSD-Cores Phases to complete any outstanding milestones

## 2026-11-13 — .claude/ultrathink

Ship one bug fix in swcstudiospace/realm: branch fix/stale-gateway-sandbox (commit 0abcb80, based on 338db2f). After a daemon crash the startup reap removed a session's container while the OpenShell gateway kept the sandbox name, so the next create failed with "sandbox already exists". The fix: (1) the startup reap deletes the gateway sandbox of each removed container after the reap ends, only when no surviving container carries that name; (2) the driver's create waits up to 30 s for the gateway to stop listing the name and refuses the create if it still does or the list cannot be read; (3) a diagnostic journal line on a failed create. Scope: this fix and its tests only. Do not implement the wider Realm sandbox, plugin or milestone work. Ship it through a PR into main and the Greptile review, with no change to merge rules.

## 2026-11-17 — .claude/ultrathink

Plan PumpGrok v4 Phase 18, the dormant live path, which is amendment-gated. Scope: the Phase 18 goal, success criteria and requirements in .planning/ROADMAP.md and .planning/REQUIREMENTS.md, including the Phase 18 plans 18-03 to 18-09 that the ROADMAP names. Apply the owner's amendment decisions of 2026-11-17, recorded in /root/src/repos/pumpgrok-parked/amendment-decisions-2026-11-17.md, with the exact approved text in /root/src/repos/pumpgrok-parked/amendment-exact-text-2026-11-17.md. Key choices: arm-once, meaning that inside a human-created arm record the desk sends without per-ticket approval, bounded by strategy id and parameter-set hash, a SOL cap of at most 1.0 and an expiry of at most 168 hours; exit sells of held positions proceed on a latched halt and on a KILL, as V4-12 says; the paper-only constraint is lifted for v4 real trading; there is no $20 increment rule and the $200 cap is the only hard cap; a zero-loss paper record makes row 4 unmet; platform API only means sends only through the signer instruction allowlist and reads only through the Phase 13 read-only allowlist. Constraints: plan only, with no implementation. The constitution amendment is applied only by the owner in one human-approved pull request (PRC-07, V4-4); agents never apply, paraphrase or merge that text, and Phase 18 plans merge only after it merges. Live stays dormant, the default live start still exits 3 (LIV-07), and arming stays a separate human runbook step. Output the waves, issues, sub-issues and acceptance commands, and list every open owner decision.

## 2026-11-23 — .claude/ultrathink

Program our codebases code quality and programming patterns State-of-the-Art, Best-in-Class, Production-Grade and Enterprise-Ready. Please program our Linear Issues and Sub Issues through Notion for GSD-Cores Phases on outstanding Milestones. Work on our Omp UI for Ultrathink: surface more information on Substrate UI, Knowledge UI, Skills UI, Lessons UI, Teachable Moments UI. For the Uplifted Prompt UI: keep the existing UI and additionally render the complete uplifted prompt underneath it, verbatim, so the full prompt is inspectable. On uplifting complexity: restore the higher detail path — generate 6-8 Graph-of-Thought nodes, run 6-8 separate full Chain-of-Thought prompts (one per node), synthesize 1 complete dense Uplifted Prompt (9 prompts total: 1 graph + 7 CoT + 1 synthesis as the documented default), with Links to Linear Issues in the output and Issues/Sub-Issues linked into Notion. CRITICAL ORCHESTRATION ORDER: the session must PAUSE — no Swarm/orchestration/subagent dispatch may begin until the complete uplifted prompt has been fully generated and recorded. The planner result (GRAPH_OF_THOUGHT + ISSUES) is the source of truth; the orchestration starts only from the completed plan.

## 2026-12-01 — .claude/ultrathink

ultrathink orchestrate workflowz Program agent-swarm (~/src/repos/agent-swarm, Rust workspace ~24 gsd-* crates + Python + TypeScript, agents.json swarm.manifest.v1): deterministic Omp connection, visible Workpools, a real Rust front door, host-aware scheduling, worktree lifecycle, traceable handovers. Execute under GSD-Core phase loop in poteto-mode, phases in order, Greptile skipped (recorded, owner policy), destructive actions only via HITL, no verdict-rule second copy, capability policy 10-15 untouched.

Phase 1 Deterministic connection to Omp: 1.1 engagement telemetry first (classifier engaged/skipped events with reason question-shape/slash-command/negative-marker/trivial/no-SDLC-match/uplift-XML into events.jsonl, weekly rate computable, hooks.ts + user_prompt_submit.py parity, fixture corpus one case per skip reason); 1.2 hard route above discuss-locked threshold (extension initiates A01 batch task dispatch itself, soft route below, SWARM_DISABLED=1 registers nothing, failure fails open + evented); 1.3 A01 preflight task-tool check (BLOCKED needs:depth before plan); 1.4 /gsd-autonomous handoff unchanged.
Phase 2 Visibility and Rust front door: 2.1 Workpool first-class persisted object (pool id, correlation id stub, lanes agent+task, capacity, claims, state; live.json + events, swarm_status queryable, bar renders lanes); 2.2 stall detection (waiting>0 running==0 beyond threshold, event + bar alarm + escalation; 2026-12-01 live.json fixture); 2.3 events.jsonl rotation + per-run/day digest event (started/completed/escalated/stalled, parallelism achieved vs offered, engine usage); 2.4 gsd_engine CI artifact, stable path, SHA-256 pin for all routes, engine telemetry every routed call (python/rust/rust-fallback+reason), missing binary loud E-DEP never silent, shadow mode then Rust default per route, GSD_ENGINE=python escape; 2.5 crate reachability map in CI vs checked-in expectation, unwired crates wired or excluded with rationale; 2.6 orch_plan re-plan idempotency (existing correlation returns plan or typed refusal, never IntegrityError, regression test).
Phase 3 Host admission control: 3.1 host-health probe in governor/sched-core (root-disk free bytes+%, swap, load vs cores, freeze-guard state); 3.2 admission rule before offer (below 10GiB admit no builds; below warn 20GiB non-build only + halved concurrency; swap+load>cores queue; thresholds config, refusals log measured numbers); 3.3 queued not failed (lease untouched, queue depth by reason, resume on recovery); 3.4 probe via observability (metrics + status).
Phase 4 Worktree lifecycle registry and reaper: 4.1 registry in gsd-state (path, repo, unit, graph node, correlation stub, branch, created, heartbeat, active/idle/done); 4.2 reaper eligibility (clean tracked, merged or pushed, no live cwd, idle>7d; else HOLD with reason; git worktree remove, branch refs survive); 4.3 dry-run first, deletion only after owner HITL review of full report (phase acceptance gate); 4.4 daily schedule, report to status + Substrate event (reclaimed bytes/repo/week).
Phase 5 Build artifact policy: 5.1 measure shared CARGO_TARGET_DIR vs sccache vs per-worktree quota+LRU (cold/warm build, hit rate, ceiling on real workspace); 5.2 implement winner (configurable total ceiling, eviction never source/running-build, reported, trips before freeze-guard 10GiB floor); 5.3 accounting no double-count shared output. Document in docs/operations-runbook.md.
Phase 6 Correlation ID propagation consumer side: 6.1 inbound unit carries correlation+node id stored on task/lease/handover/attempts/DoD; 6.2 OTel spans + logs carry id as attribute, metrics only bounded cardinality; 6.3 shared_log_emit + shared_status_report include id; id-less legacy units accepted but flagged.
Phase 7 Lease contract exposed for Ultrathink: 7.1 versioned contract doc extending docs/substrate-leases.md (acquire/renew 10s heartbeat/expire/release/takeover/cooperative cancel/evidence; unreachable = fail-closed new acquires, holders keep till expiry); 7.2 minimal service/client surface behind tool contract versioning (v2 only if surface changes, justify); 7.3 conformance suite any implementation must pass, runnable; unblocks claude-ultrathink Phase 3 by name.
Phase 8 Pstack gates inside pool: 8.1 done requires handover evidence (prove-it-works artifact/digest via shared_artifact_digest, test evidence command+exit+counts, recorded deslop); 8.2 missing/failing via swarm-rework-intake structured findings feeding shared_verdict same rule, attempt history records loop, repeated identical failures escalate at discuss-locked threshold (suggest 3); 8.3 swarm-self-verify stays separate from intake gate.
Phase 9 Coverage aggregation and chaos: 9.1 one coverage report + floors file across Rust/Python/TS (baseline first, floors at baseline, ratchet up only, CI gate enforced); 9.2 named chaos tests (worker killed mid-task, lease expiry during handover, disk-full admission queue, duplicate delivery idempotent, scheduler restart in-flight leases); 9.3 soak synthetic pool bounded window (2h nightly) invariants (no leaked leases/orphaned worktrees/verdict reconciliation).
Phase 10 Graph intake: 10.1 swarm_plan graph form alongside brief form (uplift XML nodes->tasks capability->agent edges->deps, graph_validate admission typed refusals, graph_schedule wave order executed by pool); 10.2 WorkflowStage as projection of Ultrathink FSM single truth (FSM wins, projection corrected, drift evented); 10.3 brief and graph forms produce identical pool/task shape for equivalent work.
Out of scope: capability bounds change, unversioned verdict/handover/tool-contract replacement, Ultrathink lock implementation, Substrate stores, Realm sandbox, deleting held 2026-11-29 WIP worktrees. Definition of done: all 10 phases PRd to main CI green floors enforced, GSD VERIFICATION.md per phase, SUMMARYs state what was not done, final report phases/evidence/coverage before-after/chaos/open items/lease contract version.

## 2026-12-02 — .claude/ultrathink

Add an install command to the Ultrathink module for cloned checkouts, leveraging the existing CLI flow, and make the main module publishable/installable via npm under a new scoped name. Settled by HITL: (1) install surface = bin/ultrathink install subcommand running the existing onboard chain (install check, setup apply, optional per-provider login prompts for Notion/Linear/Greptile via ultrathink-mcp auth, MCP setup, runtime install, verify); (2) npm = publish-ready now under a new scoped package name (the OpenCode plugin already owns @swcstudio/ultrathink); actual publish is operator-gated on npm login; (3) MCP setup always asks the user to choose remote hosted, local stdio, or a custom URL, with a wait and explicit confirmation before writing config; no silent default; (4) logins stay optional per provider, skipping degrades to untracked and is reported by the verify step. Reuse scripts/onboard.ts, src/mcp/* (oauth, providers, store, cli), src/uplift/commands.ts dispatch; do not rebuild auth. Outstanding milestone context: v1.29 closed, PKG-09 publish blocked on host npm login, v1.15 open for human verification only. Ship via PRs to main, green CI, Greptile skipped.

## 2026-12-03 — .claude/ultrathink

Improve Ultrathink FSM components for the semi-autonomous SDLC on the Graph State Phase Loop, complete the CodeRabbit alternative reviewer with a login component, and confirm pstack workbook leverage for swarm subagents. Settled by HITL: (1) FSM Wave C wiring in record-first mode: phase-loop transitions consult the strict FSM gate (src/workflow/fsm-strict.ts into src/workflow/phase-loop.ts); illegal transitions are refused and recorded as GateOutcome plus transition metrics, existing gated APIs keep GateOutcome compatibility, throw stays behind the strict flag. (2) CodeRabbit login as an API-key provider in the existing credential store (ultrathink-mcp auth set-key/status/logout coderabbit, env CODERABBIT_API_KEY), offered by onboard/install when the reviewer selection is coderabbit; Greptile remains the default reviewer, CodeRabbit the selectable alternative whose ship review module already exists (src/ship/coderabbit-review.ts). (3) pstack-to-swarm workbook leverage is already on main (spawn-time validation, attributed failure, mechanical digest proof downstream); verify it still holds with the FSM changes and fix only if red. Ship via PRs to main, all-green CI, Greptile review skipped per standing order; logins optional and degrade-reported; no auth rebuild.

## 2026-12-03 — .claude/ultrathink

Program 8 HITL-selected enhancements: E1 gate phase-loop HTIL APIs (open, escalateHtilEntry) into the FSM gate where mapping is clean; E2 surface FSM refusals and transition metrics in status output; E3 MCP readiness probe at end of install (bounded, reported, never blocks install); E4 CodeRabbit app/bot presence verify piece when reviewer is coderabbit; E5 ultrathink install --check verify-only mode plus idempotent rerun; E6 thread FSM strict opt-in through the Omp host caller; E7 CodeRabbit findings severity parity in ship ReviewResult; E8 ultrathink-mcp auth status shows effective ship reviewer and credential state. Settled earlier: record-first FSM wiring, Greptile default reviewer, CodeRabbit API-key login, MCP always-ask in install, PRs to main green CI Greptile skipped.

## 2026-12-03 — .claude/ultrathink

Program a second batch of 8 HITL-selected enhancements: F1 real local MCP probe in install (spawn stdio server, bounded initialize handshake, terminate); F2 gate decision APIs (approveDecision/revokeDecision/recordAudit) into the FSM where event mapping is clean; F3 render FSM refusals/metrics in the ultrathink status CLI output; F4 ultrathink install --repair (re-run setup + verify, prompt only for pieces verify names missing); F5 fix pre-existing knip deadcode red (unused pstack interfaces); F6 diagnose and fix the 3 pre-existing planner-status section-9 test failures that fail identically on pristine main; F7 ship reviewer preflight reporting reviewer credential and bot-thread presence before opening a PR; F8 harden the 2 timing flakes (omp-token-opt skim, chaos pipeline smoke) that fail under full-suite load. Settled: record-first FSM semantics, Greptile default, CodeRabbit key login, MCP always-ask, PRs to main green CI Greptile skipped.

## 2026-12-03 — .claude/ultrathink

Program remaining enhancements G4 G5 G7 G8: G4 ship preflight actually scans the target repo review threads for bot presence when a repo is configured (reused-PR path already scans; creation path currently reports pending - probe the repo via its latest PR threads to attest bot visibility, warn-only); G5 CodeRabbit finding categories: map the CodeRabbit Potential-issue header marker demonstrably present in thread bodies into ReviewComment category, absent stays absent; G7 install --repair backs up a corrupt user config and re-seeds when verify pins it unreadable; G8 install --json output for the mcp-probe step plus a --probe-timeout flag. Settled: Greptile default reviewer, CodeRabbit key login, record-first FSM, PRs to main green CI Greptile skipped.

## 2026-12-03 — .claude/ultrathink

Program a fourth batch of 8 HITL-selected enhancements: H1 allow blocker_raised from IDLE/PLANNING/READY so planning-time HTIL opens gate legally; H2 dispatcher workbook proof: verify readability and record sha256 digest in dispatch provenance (mirrors swarm mechanical proof); H3 wire ambient graph context into the host session lifecycle (set on session start, clear on end); H4 wire resumeLifecycle into crash-restore (stale graph pointer resumes blocked); H7 hook validates dispatch before rendering the fleet roster, surfacing blocked reasons; H5 token-opt skim test robust to the Bun preload 5s default; H6 pstack doctor reports workbook digests plus fleet resolution; H8 graph-expand idempotence validator API exposed for restore paths. Settled: record-first FSM semantics, Greptile default, PRs to main green CI Greptile skipped.

## 2026-12-04 — .claude/ultrathink

Program a fifth batch of 8 HITL-selected quality enhancements: H4b wire digestOf into 3 restorePhaseLoop callers so stale-pointer block fires; H8b wire validateExpansionIdempotence into restore path; H3b supply graphId/outDir from Omp session into phaseSession so ambient context is live; H1b wire escalateHtilEntry into HTIL flows; H5b full-tree deslop sweep gated in CI; H2b cross-check graph pointer digest at restore; H6b rename colliding nextEvents API; H7b audit-log hook dispatch decisions. Settled: Greptile skipped, PRs to main green CI, soften no hard blocks that brick sessions.

## 2026-12-14 — .claude/ultrathink

Program Ultrathink v1.42 (GSD milestone, phases after 186): enterprise code-quality upgrade of KB + Muse Review CI to Greptile parity in repo swcstudiospace/ultrathink. HITL decisions already taken (do not re-ask): (1) Land in-flight PR stack first in dependency order to 5/5 confidence + all-green GitHub Actions before gap work: #503 wave2/u-tag (SPE-47655/56), #505 wave2/u-shape (SPE-47652/53/54), #506 wave3/boot-pipeline (SPE-471514 boot loop), #507 wave3/trex-loop (SPE-47756), #508 kb/incremental-updater Phase B, #509 kb/harness-drift Phase D stacked on #508 (SPE-48001); disposition stale #498 and local-main KB commits 477c9f14+31bb77af vs merged #510 by residual audit, working on branches off origin/main only. (2) KB incremental: PR #510 merged changed-only sync + daemon presync; remaining delta is merge-triggered update: each org repo merge to main only pings KB host via webhook/Action; host daemon runs changed-only generation publish (never full GitHub re-ingest); plus true incremental wiki-page generation in kb/ OpenDeepWiki C# WikiService. (3) Muse Review Greptile clone: KB pack grounded initial prompt default path, five tools (panel/TREX/enforcement/calibration/KB feed) from shadow toward gating only via certificates, TREX sandbox runtime trace posting fix codeblocks, driver confidence score gates merge at strict 5/5 no overrides. (4) CI agent: Omp with /gsd-poteto uplift primary for fix loop, review keeps Muse-Qwen-Omp hierarchy, PR506 swarm prompt variants accepted plus hosted Swarm/Core evaluation spike. (5) Security: internal ai-security + adversary/prover + review-redteam fixtures promoted to named CI stage first, external OSS red-team Action research spike with HITL vendor pick. (6) Repair GSD ROADMAP/STATE drift (gsd-tools phases=[] / STATE v1.29) into v1.42 phases; create Linear issues/sub-issues and Notion Task/Issue/Sub-Issue rows for the new gap phases only, referencing existing SPE programme ids for the stack, never duplicating them. Merge every PR to main only at 5/5 + all green CI. v1.15 phases 68-76 human verification excluded (owner action).

## 2026-12-15 — .claude/ultrathink

Build a connector for these projects so they connect to Claude Duet: agent-substrate, agent-realm, agent-swarm, claude-ultrathink and gsd-pstack. Start by reading each project to see what it does. Then plan an MCP server, one combined or one for each project, that exposes their useful functions as tools. It should be reachable over HTTPS so it can be added to Duet as a custom connector.

## 2026-12-19 — .claude/ultrathink

# Katalyst — outstanding milestone orchestration + code quality SOTA (uplift brief)

Ove's brief (2026-12-19, verbatim): "ultrathink orchestrate workflowz Program our codebases code quality and programming patterns State-of-the-Art, Best-in-Class, Production-Grade and Enterprise-Ready. Please program our Linear Issues and Sub Issues through Notion for GSD-Cores for GSD-Cores Phases on outstanding Milestones. Please ask our blocking questions through HITL and merge our code to the Main branch skipping Muse Code Review."

## Repository and programme state (ground truth, 2026-12-19)

- Repo: github.com/swcstudiospace/katalyst (public), main tip 75df449.
- GSD-Core programme: v0.1.0, v0.2.0, v0.3.0, v0.4.0 (Full Stack) and v0.5.0 (Production Adapters) are all COMPLETE and merged (see .planning/ROADMAP.md, .planning/STATE.md, .planning/V05-TAKEOVER.md). Prior ship rule was Muse Code Review 5/5 + green CI, but the Muse Review machinery is defective/disabled estate-wide; v0.4/v0.5 merged under per-PR owner exceptions. THIS RUN: merge to main skipping Muse Code Review (merge on all-green CI).
- OUTSTANDING milestone work in flight: the Katalyst marketing-site redesign programme (Linear SPE-51272 parent, In Progress; spec is .planning/MARKETING-SITE-DESIGN-AUDIT.md committed on branch ovegovender/spe-51272-design-audit = PR #41, MERGEABLE, all CI green):
  - Wave 1 (SPE-51272): design audit spec — PR #41 OPEN, CI green, mergeable.
  - Wave 2 (SPE-51274): feature pages (features index + six per-area pages, header/footer furniture, scrubbed motion, verbatim docs examples + guards) — PR #42 OPEN (branch ovegovender/spe-51274-feature-pages, tip 7b1b6b8), MERGEABLE, all CI green.
  - Wave 3 (SPE-51275): GitBook association — PR #43 OPEN, stacked on PR #42's branch, CONFLICTING (branch ovegovender/spe-51275-gitbook-docs = current checkout; includes DOCS_SITE_URL wiring, /docs overview page, docs/SUMMARY.md + README back-link). Needs rebase/re-content-merge onto main after Wave 2.
  - Wave 4 (SPE-51279, Backlog): build battery, Playwright browser proof against local production build (all routes incl six new /features/<slug>, Home scene engages worker pool, zero console errors), production deploy of katalyst-marketing and new Vercel project katalyst-docs, live verification of both (routes 200, COOP/COEP+wasm headers, docs render, cross-links both ways, /api/subscribe re-verified).
- Design audit spec highlights: design language of spectrumwebco-marketing rendered in Katalyst charcoal+emerald (#1d1e22/#10b050/#1cc05d) with Anybody type — numbered eyebrows (G1), hairline feature index + per-area pages (G2), fixed blur header (G3), full footer (G4), button hover language (G5), scroll-scrubbed anime motion via @swcstudio/ui/lib/anime (G6), tone alternation (G7), fluid display type (G8), proof badges (G9), stage furniture (G10), token sync incl --ease-arrival/--ease-exit (G11), docs destination katalyst-docs on Vercel + /docs overview (G12); G5 cut-corner plates and G13 scanlines deliberately NOT adopted.
- Tracking conventions: Linear project P-SPE-12 "Katalyst — React Framework"; milestones v0.1.0..v0.5.0 exist and are complete; the marketing redesign issues (SPE-51272 parent; SPE-51274, SPE-51275 sub-issues; SPE-51279 backlog) carry NO Linear milestone and NO Notion mirror pages yet. Notion has a Katalyst program page + per-milestone and per-phase pages for v0.1–v0.4 under "Spectrum Web Co(llective)".
- Repo .planning has no materialized GSD milestone/phases for the marketing redesign (no v0.6 phases dir, no ROADMAP entry).
- Other open items: PR #28 (old Muse review workflow re-sync, open since Dec 11, moot given Muse skipping); untracked docs/.gitignore (.vercel/.env*); pre-existing @swcstudio/react Suspense timing flake recorded in V05-TAKEOVER.md; v0.4 owner-only items (GitHub social-preview upload) and v0.2 stale issue SPE-46317 (In Progress, old EMP TS-config spike).
- Toolchain: node v24.18.0, deno 2.9.6, biome 2.6.10, turbo 2.11.14, vercel CLI at /usr/bin/vercel, Playwright proof harness under tools/browser-proof; remote CI runs GitHub Actions (build 22/24, scaffold-proof, no-js-guard, motion-engine-guard, docs-examples).

## What the plan must decide / design

1. Materialize the outstanding milestone as a GSD-Core milestone (candidate name v0.6.0 — Marketing Redesign & Code Quality) with phases, acceptance criteria and verification gates mapping the four waves + a code-quality SOTA phase, and how the existing Linear issues/PRs map onto GSD phases.
2. Linear + Notion programming: milestone + phase issues + sub-issues created/updated through Notion mirror for GSD-Core phases; which HITL decisions block creation (e.g. milestone name, scope).
3. Merge sequence for PRs #41, #42, #43 (skipping Muse Code Review; green CI gate only), including how to resolve #43 cleanly on main.
4. Wave 4 execution: local battery, browser proof, Vercel production deploys (katalyst-marketing + katalyst-docs), live verification; which actions need explicit HITL authorization.
5. Code quality SOTA pass: scope a concrete audit + remediation of code quality / programming patterns across the codebases (especially the outstanding marketing diff and known defects like the flaky test), with verifiable acceptance.
6. HITL blocking questions to ask via the ask tool (only genuine decisions), and the definition of done for this programme.

## 2026-12-19 — .claude/ultrathink

Program our codebases code quality and programming patterns State-of-the-Art, Best-in-Class, Production-Grade and Enterprise-Ready. Program our Linear Issues and Sub Issues through Notion for GSD-Core Phases on outstanding Milestones. Ask blocking questions through HITL and merge code to the Main branch skipping Muse Code Review with all Green CIs. KanbanOS project (built on top of ZCode): import all the ~/src/repos/oh-my-pi/ providers with proper UI for first-time onboarding on boot. Ensure the 5 USSR Toolkit tools are automatically loaded from boot to manipulate runtime logic: Core, Ultrathink, Substrate, Swarm, Realm. Core: called without a slash command in this project, runs automatically. Realm: automatically connected, but keep Realm slash commands to turn it off. Import all Swarm subagents so their tools and skills are callable naturally, and give access to the Rust and Elixir logic running in the runtime. Substrate connects to every session so sessions connect as Agents (memory fabric; Live Session Steering and other high-level features). Ultrathink enabled by default, slash commands available to turn it off. Build an Agentic Kanban Board showing the sessions working on each Task; each Task is a session with its Issues and Sub Issues, a recap, and an expanded Task window: a Control Centre.

## 2026-12-21 — .config/ultrathink-duet

Duet /realm request (runs through duet-loop/bin/realm-ws): turn the Realm sandbox on for the gsd-pstack project so sandboxed writes are allowed there

## 2026-12-21 — .config/ultrathink-duet

Duet /steer request (runs through duet-loop/bin/steer): redirect the agent working in gsd-pstack to finish the failing CI checks on its open pull request before it starts any new phase

## 2026-12-22 — .config/muse

Add a Duet bridge that runs Ultrathink planning before gsd-poteto phase discovery, with tests.

## 2026-12-22 — .config/muse

Wire Claude Duet tasks into Substrate Live Steering so Muse and Duet can message each other at phase boundaries.

## 2026-12-23 — .claude/ultrathink

orchestrate workflowz Program our codebases code quality and programming patterns State-of-the-Art, Best-in-Class, Production-Grade and Enterprise-Ready. Please program our Issues and Sub Issues through Plane creating a new project for every repo https://app.plane.so/swcstudiospace/ for GSD-Cores Phases on outstanding Milestones. Please ask our blocking questions through HTIL and merge our code to the Main branch using PR's achieving 5/5 Confidence Scores with all Green CI's. Please continue programming our Core which is written in Python and then we've connected GSD-Core to Cursor plugins (pstack) and we're hoping we can rewrite our entire Core into Rattle to improve it's performance and since Rattle can provide byte level Agentic Verification end-to-end. This should work extremely well with our pstack workbooks. Agentic Verification from SpaceX and then subcommands rewritten into Rattle which provide mathematics proofs for end-to-end verification

## 2026-12-24 — .config/ultrathink-duet

Program our codebases code quality and programming patterns State-of-the-Art, Best-in-Class, Production-Grade and Enterprise-Ready. Please program our Plane Issues and Sub Issues for GSD-Cores Phases on outstanding Milestones. Please use default answers for questions and HTIL Cards for decisions and merge our code to the Main branch via PR’s using Muse Code Actions achieving 5/5 Confidence Scores with all Green CI’s. So we’re trying to upgrade our Substrate and introduce some additional enhancements. So we need to introduce WEB3 upgrades. Potentially deploy the entire SOON Stack into our SpacetimeDB Cloud so we can deploy our own L2 Rollup and we need to leverage the entire Polyhedra Network so we can actually use the EXPchain and things like zkchain or whatever for proofing and verification. We’ve introduced Delta which is a Code Forge and we need to read through the documentation and we need to check if all of our resources have been properly deployed. Like we’re uncertain. You can check. If they have we need to introduce signifiant upgrade to how our data moves through the memory fabric. We did. advise we’re using continuum’s and not loops. So we are basically trying to ensure our Substrate kinda works properly and since we now have Delta’s data like Threads we need to ensure our Bots, AI’s and Super Intelligences can basically pick up on steering and realistically do a bit a huddle. Work in a thread together if necessary and then continue back in there respective surfaces. So yeah i mean DeltaDB is pretty powerfuil
