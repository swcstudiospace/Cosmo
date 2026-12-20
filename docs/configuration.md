# Configuration inventory

This inventory covers names proven from production Python source only.
It does not cover shell, YAML, interpolation-only inputs, arbitrary plugins, or embedded child-program code.
A listed name does not imply that the setting is enabled or configured.
The table records names and purposes only.

| Variable | Purpose |
| --- | --- |
| `AI_GATEWAY_API_KEY` | Authenticates provider requests routed through AI Gateway. |
| `AI_GATEWAY_API_KEY_FILE` | Names a protected file supplying AI_GATEWAY_API_KEY: Authenticates provider requests routed through AI Gateway. |
| `ANTHROPIC_API_KEY` | Authenticates Anthropic API requests. |
| `ANTHROPIC_API_KEY_FILE` | Names a protected file containing the Anthropic API credential. |
| `ANTHROPIC_OAUTH_TOKEN` | Authenticates Anthropic requests using OAuth. |
| `ANTHROPIC_OAUTH_TOKEN_FILE` | Names a protected file supplying ANTHROPIC_OAUTH_TOKEN: Authenticates Anthropic requests using OAuth. |
| `ASC_ISSUER_ID` | Identifies the App Store Connect API issuer. |
| `ASC_ISSUER_ID_FILE` | Names a protected file containing the App Store Connect issuer identifier. |
| `ASC_KEY_ID` | Identifies the App Store Connect API key. |
| `ASC_KEY_ID_FILE` | Names a protected file containing the App Store Connect key identifier. |
| `ASC_PRIVATE_KEY` | Provides the App Store Connect signing private key. |
| `ASC_PRIVATE_KEY_FILE` | Names a protected file containing the App Store Connect signing key. |
| `AWS_ACCESS_KEY_ID` | Identifies the AWS access key used for Bedrock Converse requests (SigV4 is applied by the transport). |
| `AWS_PROFILE` | Names the AWS shared-config profile used for Bedrock Converse requests. |
| `AWS_SECRET_ACCESS_KEY` | Authenticates AWS requests for Bedrock Converse (SigV4 is applied by the transport). |
| `AWS_SESSION_TOKEN` | Session token paired with temporary AWS credentials for Bedrock Converse requests. |
| `AZURE_OPENAI_API_KEY` | Authenticates Azure OpenAI API requests. |
| `AZURE_OPENAI_API_KEY_FILE` | Names a protected file supplying AZURE_OPENAI_API_KEY: Authenticates Azure OpenAI API requests. |
| `CEREBRAS_API_KEY` | Authenticates Cerebras API requests. |
| `CEREBRAS_API_KEY_FILE` | Names a protected file supplying CEREBRAS_API_KEY: Authenticates Cerebras API requests. |
| `CLOUDFLARE_API_KEY` | Authenticates Cloudflare AI provider requests. |
| `CLOUDFLARE_API_KEY_FILE` | Names a protected file supplying CLOUDFLARE_API_KEY: Authenticates Cloudflare AI provider requests. |
| `CODEX_ACCESS_TOKEN` | Authenticates Codex Responses requests with a ChatGPT-account access token. |
| `CONTAINER_HOST` | Selects the Podman API endpoint inherited by the sandbox-control openshell/podman CLIs. |
| `COPILOT_GITHUB_TOKEN` | Authenticates GitHub Copilot provider requests. |
| `COPILOT_GITHUB_TOKEN_FILE` | Names a protected file supplying COPILOT_GITHUB_TOKEN: Authenticates GitHub Copilot provider requests. |
| `CURSOR_API_KEY` | Authenticates Cursor provider requests. |
| `CURSOR_API_KEY_FILE` | Names a protected file containing the Cursor provider credential. |
| `DEEPSEEK_API_KEY` | Authenticates DeepSeek API requests. |
| `DEEPSEEK_API_KEY_FILE` | Names a protected file supplying DEEPSEEK_API_KEY: Authenticates DeepSeek API requests. |
| `DISCORD_BOT_TOKEN` | Authenticates the Discord connector. |
| `DISCORD_BOT_TOKEN_FILE` | Names a protected file containing the Discord connector credential. |
| `FIREWORKS_API_KEY` | Authenticates Fireworks API requests. |
| `FIREWORKS_API_KEY_FILE` | Names a protected file supplying FIREWORKS_API_KEY: Authenticates Fireworks API requests. |
| `FLEET_COORDINATOR_TOKEN` | Authenticates requests to the Fleet coordinator. |
| `FLEET_COORDINATOR_TOKEN_FILE` | Names a protected file containing the Fleet coordinator credential. |
| `FLEET_COORDINATOR_URL` | Selects the approved Fleet coordinator endpoint. |
| `FLEET_COORDINATOR_URL_FILE` | Names a protected file supplying FLEET_COORDINATOR_URL: Selects the approved Fleet coordinator endpoint. |
| `GEMINI_API_KEY` | Authenticates Gemini API requests. |
| `GEMINI_API_KEY_FILE` | Names a protected file containing the Gemini API credential. |
| `GH_TOKEN` | Authenticates GitHub CLI and GitHub integrations. |
| `GH_TOKEN_FILE` | Names a protected file supplying GH_TOKEN: Authenticates GitHub CLI and GitHub integrations. |
| `GITHUB_EVENT_NAME` | Set by the GitHub runner; the Desktop pre-job guard refuses pull_request_target and, for non-private repositories, events other than push, workflow_dispatch, pull_request, and a schedule whose ref is the default branch. |
| `GITHUB_EVENT_PATH` | Set by the GitHub runner; the Desktop pre-job guard reads the event payload there to refuse fork pull requests. |
| `GITHUB_PATH` | Set by the GitHub runner; after allowing a job, the Desktop pre-job guard appends the job's ~/.local/bin and ~/.cargo/bin there. |
| `GITHUB_REF` | Set by the GitHub runner; the Desktop pre-job guard admits a public schedule only when this is refs/heads and the repository default branch. |
| `GITHUB_REPOSITORY` | Set by the GitHub runner; the Desktop pre-job guard checks it against its repository allowlist and the event payload. |
| `GITHUB_RUN_ID` | Binds the eventstream IT ownership record to one GitHub Actions run. |
| `GITHUB_SHA` | Records the source commit identifier as evaluation-history provenance. |
| `GITHUB_TOKEN` | Authenticates GitHub API requests. |
| `GITHUB_TOKEN_FILE` | Names a protected file supplying GITHUB_TOKEN: Authenticates GitHub API requests. |
| `GITHUB_WORKFLOW` | Names the GitHub Actions workflow that owns the eventstream IT service container. |
| `GOOGLE_API_KEY` | Authenticates Google provider requests. |
| `GOOGLE_API_KEY_FILE` | Names a protected file containing the Google API credential. |
| `GOOGLE_APPLICATION_CREDENTIALS` | Names the service-account credential file used for Vertex AI requests. |
| `GOOGLE_CLOUD_API_KEY` | Authenticates Google Cloud provider requests. |
| `GOOGLE_CLOUD_API_KEY_FILE` | Names a protected file supplying GOOGLE_CLOUD_API_KEY: Authenticates Google Cloud provider requests. |
| `GOOGLE_CLOUD_PROJECT` | Identifies the Google Cloud project used for Vertex AI requests. |
| `GREPTILE_API_KEY` | Authenticates Greptile API requests. |
| `GREPTILE_API_KEY_FILE` | Names a protected file containing the Greptile credential. |
| `GREPTILE_GITHUB_TOKEN` | Authenticates Greptile access to GitHub. |
| `GREPTILE_GITHUB_TOKEN_FILE` | Names a protected file containing the Greptile GitHub credential. |
| `GREPTILE_MCP_URL` | Selects the explicitly trusted Greptile MCP endpoint. |
| `GROK_HOME` | Selects the Grok integration home directory. |
| `GROK_PLUGIN_DATA` | Selects the Grok plugin data directory. |
| `GROQ_API_KEY` | Authenticates Groq API requests. |
| `GROQ_API_KEY_FILE` | Names a protected file supplying GROQ_API_KEY: Authenticates Groq API requests. |
| `HERMES_HOME` | Selects the Hermes integration home directory. |
| `HF_TOKEN` | Authenticates Hugging Face provider requests. |
| `HF_TOKEN_FILE` | Names a protected file supplying HF_TOKEN: Authenticates Hugging Face provider requests. |
| `HINDSIGHT_API_KEY` | Authenticates Hindsight API requests. |
| `HINDSIGHT_API_KEY_FILE` | Names a protected file containing the Hindsight API credential. |
| `HINDSIGHT_API_TOKEN` | Authenticates Hindsight API requests using a token. |
| `HINDSIGHT_API_TOKEN_FILE` | Names a protected file containing the Hindsight token. |
| `HINDSIGHT_URL` | Selects the Hindsight service endpoint. |
| `HINDSIGHT_URL_FILE` | Names a protected file containing the Hindsight endpoint value. |
| `HOME` | Provides the host home directory used by child processes. |
| `HOME_FILE` | Forwarded file-name counterpart for the child-process HOME setting. |
| `KIMI_API_KEY` | Authenticates Kimi provider requests. |
| `KIMI_API_KEY_FILE` | Names a protected file supplying KIMI_API_KEY: Authenticates Kimi provider requests. |
| `LANG` | Selects the locale inherited by child processes. |
| `LANG_FILE` | Forwarded file-name counterpart for the child-process locale setting. |
| `LC_ALL` | Selects the all-categories locale inherited by child processes. |
| `LC_ALL_FILE` | Forwarded file-name counterpart for the child-process locale setting. |
| `LC_CTYPE` | Selects the character locale inherited by child processes. |
| `LC_CTYPE_FILE` | Forwarded file-name counterpart for the child-process character locale. |
| `LINEAR_API_KEY` | Authenticates Linear API requests for connector setup and issue operations. |
| `LINEAR_API_KEY_FILE` | Names a protected file containing the Linear API credential. |
| `LOGNAME` | Identifies the host user in child processes. |
| `LOGNAME_FILE` | Forwarded file-name counterpart for the child-process login name. |
| `MCP_AUTH_TOKEN` | Authenticates bearer requests to the MCP tool server. |
| `META_API_KEY` | Authenticates Meta provider requests. |
| `META_API_KEY_FILE` | Names a protected file containing the Meta provider credential. |
| `MINIMAX_API_KEY` | Authenticates MiniMax API requests. |
| `MINIMAX_API_KEY_FILE` | Names a protected file supplying MINIMAX_API_KEY: Authenticates MiniMax API requests. |
| `MINIMAX_CN_API_KEY` | Authenticates MiniMax China API requests. |
| `MINIMAX_CN_API_KEY_FILE` | Names a protected file supplying MINIMAX_CN_API_KEY: Authenticates MiniMax China API requests. |
| `MISTRAL_API_KEY` | Authenticates Mistral API requests. |
| `MISTRAL_API_KEY_FILE` | Names a protected file supplying MISTRAL_API_KEY: Authenticates Mistral API requests. |
| `MOONSHOT_API_KEY` | Authenticates Moonshot API requests. |
| `MOONSHOT_API_KEY_FILE` | Names a protected file supplying MOONSHOT_API_KEY: Authenticates Moonshot API requests. |
| `MUSE_API_KEY` | Authenticates Muse provider requests. |
| `MUSE_API_KEY_FILE` | Names a protected file containing the Muse provider credential. |
| `NOTION_TOKEN` | Authenticates Notion connector API requests. |
| `NOTION_TOKEN_FILE` | Names a protected file containing the Notion integration credential. |
| `OMEGA_CI_AGENT_JOB_GID` | Sets the unprivileged gid CI job processes run as on the Desktop. |
| `OMEGA_CI_AGENT_JOB_HOOK` | Points the Desktop runner agent at the pre-job guard script it installs as ACTIONS_RUNNER_HOOK_JOB_STARTED. |
| `OMEGA_CI_AGENT_JOB_POLICY` | Names the Desktop runner agent's pre-job guard allowlist file; only /var/lib/omega-ci/job-policy.json (the path the shipped hook reads) is accepted. |
| `OMEGA_CI_AGENT_JOB_UID` | Sets the unprivileged uid CI job processes run as on the Desktop. |
| `OMEGA_CI_AGENT_MAX_RUNNERS` | Caps concurrent runner processes on the Desktop runner agent. |
| `OMEGA_CI_AGENT_REPOS` | Lists the owner/repo names or owner/* entries the Desktop runner pre-job guard lets run; empty refuses every job. |
| `OMEGA_CI_AGENT_RUNNER_ROOT` | Points the Desktop runner agent at the unpacked actions/runner directory. |
| `OMEGA_CI_AGENT_TOKEN` | Supplies the Desktop runner agent bearer token as a Railway variable. |
| `OMEGA_CI_AGENT_TOKEN_FILE` | Names a protected file containing the Desktop runner agent bearer token. |
| `OMEGA_CI_AGENT_WORK_ROOT` | Sets where the Desktop runner agent creates per-runner private work directories. |
| `OMEGA_CI_CONTROLLER_URL` | Selects the CI autoscaler URL the Desktop runner agent reports runner exits to. |
| `OMEGA_CI_DEMAND_PATH` | Overrides the JSON file where the CI autoscaler persists queued jobs so a restart replays them. |
| `OMEGA_CI_DESKTOP_2_CAPACITY` | Sets how many concurrent runners serverless runner swarm agent 2 takes (1-10, default 8). |
| `OMEGA_CI_DESKTOP_2_TOKEN_FILE` | Names a protected file containing the bearer token of serverless runner swarm agent 2. |
| `OMEGA_CI_DESKTOP_2_URL` | Selects the https base URL of serverless runner swarm agent 2 (agents are numbered without gaps). |
| `OMEGA_CI_DESKTOP_3_CAPACITY` | Sets how many concurrent runners serverless runner swarm agent 3 takes (1-10, default 8). |
| `OMEGA_CI_DESKTOP_3_TOKEN_FILE` | Names a protected file containing the bearer token of serverless runner swarm agent 3. |
| `OMEGA_CI_DESKTOP_3_URL` | Selects the https base URL of serverless runner swarm agent 3 (agents are numbered without gaps). |
| `OMEGA_CI_DESKTOP_4_CAPACITY` | Sets how many concurrent runners serverless runner swarm agent 4 takes (1-10, default 8). |
| `OMEGA_CI_DESKTOP_4_TOKEN_FILE` | Names a protected file containing the bearer token of serverless runner swarm agent 4. |
| `OMEGA_CI_DESKTOP_4_URL` | Selects the https base URL of serverless runner swarm agent 4 (agents are numbered without gaps). |
| `OMEGA_CI_DESKTOP_5_CAPACITY` | Sets how many concurrent runners serverless runner swarm agent 5 takes (1-10, default 8). |
| `OMEGA_CI_DESKTOP_5_TOKEN_FILE` | Names a protected file containing the bearer token of serverless runner swarm agent 5. |
| `OMEGA_CI_DESKTOP_5_URL` | Selects the https base URL of serverless runner swarm agent 5 (agents are numbered without gaps). |
| `OMEGA_CI_DESKTOP_CAPACITY` | Sets how many concurrent runners the first Desktop runner agent takes (1-10). |
| `OMEGA_CI_DESKTOP_TOKEN_FILE` | Names a protected file containing the bearer token shared with the Desktop runner agent. |
| `OMEGA_CI_DESKTOP_URL` | Selects the https base URL of the Desktop runner agent. |
| `OMEGA_CI_EVENTS_PATH` | Overrides the JSONL file the CI autoscaler appends redacted events to. |
| `OMEGA_CI_GITHUB_APP_ID` | Identifies the GitHub App the CI autoscaler authenticates as. |
| `OMEGA_CI_GITHUB_APP_KEY_FILE` | Names a protected file containing the CI autoscaler GitHub App private key. |
| `OMEGA_CI_GITHUB_INSTALLATION_ID` | Identifies the GitHub App installation the CI autoscaler uses. |
| `OMEGA_CI_GITHUB_PAT_FILE` | Names a protected file containing a fallback-free PAT used only when no GitHub App is configured. |
| `OMEGA_CI_IDLE_GRACE_S` | Sets how long an idle CI runner waits for work before it is reaped. |
| `OMEGA_CI_LABELS` | Sets the runner labels the CI autoscaler pool carries and matches jobs against. |
| `OMEGA_CI_MAX_RUNNERS` | Caps concurrent CI autoscaler runners (1-10 with one agent; at most the sum of agent capacities in a swarm). |
| `OMEGA_CI_ORG` | Names the GitHub organisation whose self-hosted runner group the CI autoscaler serves. |
| `OMEGA_CI_PUBLIC_REPOS` | Opts listed public repositories or owner/* (covered by OMEGA_CI_REPOS) into the CI autoscaler; each workflow run is verified same-repository and not a fork before a runner is launched. |
| `OMEGA_CI_PUBLISHER` | Selects the CI autoscaler event publisher (jsonl, null or eventstream). |
| `OMEGA_CI_REPO` | Names the owner/repo the CI autoscaler serves in repository scope. |
| `OMEGA_CI_REPOS` | Restricts the CI autoscaler to a comma-separated allowlist of owner/repo names or owner/* (every non-fork repository of that owner). |
| `OMEGA_CI_RUNNER_GROUP` | Names the GitHub runner group used for CI autoscaler runners. |
| `OMEGA_CI_RUNNER_GROUP_ID` | Gives the numeric GitHub runner group id used when minting JIT runner configs. |
| `OMEGA_CI_SCOPE` | Selects org-wide or single-repository scope for the CI runner autoscaler. |
| `OMEGA_CI_WAKE_BUDGET_S` | Bounds the total time spent waking the Desktop runner agent. |
| `OMEGA_CI_WEBHOOK_SECRET_FILE` | Names a protected file containing the workflow_job webhook HMAC secret. |
| `OMEGA_PRIME_AGENT_STATE_DIR` | Selects the agent data folder for sessions, memory, skills and intake; defaults to the state directory's agent folder. |
| `OMEGA_PRIME_APPROVALS_FILE` | Selects the external approval grants file. |
| `OMEGA_PRIME_APPROVALS_SHA256` | Pins the expected digest of the approval grants file. |
| `OMEGA_PRIME_AUDIT_LOG` | Selects the destination for Omega Prime audit events. |
| `OMEGA_PRIME_BWRAP_BIN` | Selects the bubblewrap executable used for sandboxing. |
| `OMEGA_PRIME_CLARIFY_SOCKET` | Names the per-run clarify broker socket an engine child uses to ask the operator a question. |
| `OMEGA_PRIME_COMMAND_LOG` | Selects the command history log destination. |
| `OMEGA_PRIME_CRON_LATENESS_GRACE_SECONDS` | Sets the maximum accepted lateness for scheduled actions. |
| `OMEGA_PRIME_DASHBOARD_PORT` | Sets the default loopback port for the local Command Center dashboard (default 7421). |
| `OMEGA_PRIME_DELEGATE_DEPTH` | Set by the engine for a child omp run: how many delegate hops deep this MCP server is. An unreadable value fails closed (no further delegates). |
| `OMEGA_PRIME_DELEGATE_MAX_DEPTH` | Set by the engine for a child omp run: the parent's delegate depth cap (default 2), so a child never widens it. An unreadable value fails closed. |
| `OMEGA_PRIME_DESK_BUS_URL` | Selects the desk message-bus endpoint. |
| `OMEGA_PRIME_DESK_BUS_URL_FILE` | Names a protected file containing the desk message-bus endpoint. |
| `OMEGA_PRIME_DESK_CHILD_MODEL` | Selects the model used for the managed desk child process. |
| `OMEGA_PRIME_DESK_CHILD_MODEL_FILE` | Names a protected file containing the desk child model setting. |
| `OMEGA_PRIME_DESK_CHILD_PROVIDER` | Selects the provider used for the managed desk child process. |
| `OMEGA_PRIME_DESK_CHILD_PROVIDER_FILE` | Names a protected file containing the desk child provider setting. |
| `OMEGA_PRIME_DESK_DOCS_INDEX` | Selects the desk documentation index endpoint. |
| `OMEGA_PRIME_DESK_DOCS_INDEX_FILE` | Names a protected file containing the desk documentation endpoint. |
| `OMEGA_PRIME_DESK_NOTIFY_URL` | Selects the desk notification endpoint. |
| `OMEGA_PRIME_DESK_NOTIFY_URL_FILE` | Names a protected file containing the desk notification endpoint. |
| `OMEGA_PRIME_DISPATCH_CONFIRM` | Confirms dispatch operations requiring the Fleet credential helper. |
| `OMEGA_PRIME_DISPATCH_CONFIRM_FILE` | Names a protected file containing the dispatch confirmation token. |
| `OMEGA_PRIME_ENGINE` | Controls whether engine execution is enabled or required. |
| `OMEGA_PRIME_ENGINE_STAGE` | Names the GSD stage (plan or execute) an engine run is on, so staged turns and their delegates pick the stage model. |
| `OMEGA_PRIME_ENGINE_TMUX` | Controls tmux session attachment for engine jobs. |
| `OMEGA_PRIME_ENGINE_UNSANDBOXED` | Opts engine execution out of the sandbox. |
| `OMEGA_PRIME_EVALS_JUDGE_API_KEY` | Authenticates requests to the live evaluation judge. |
| `OMEGA_PRIME_EVALS_JUDGE_ENABLED` | Enables the live-model evaluation judge. |
| `OMEGA_PRIME_EVALS_JUDGE_ENDPOINT` | Selects the live evaluation judge endpoint. |
| `OMEGA_PRIME_EVALS_JUDGE_MODEL` | Selects the model used by the live evaluation judge. |
| `OMEGA_PRIME_EVALS_REGRESS_THRESHOLD` | Sets the minimum per-case score drop counted as an evaluation regression. |
| `OMEGA_PRIME_IMAGE_ROLLOUT` | Selects the staged or direct image rollout mode for deployments. |
| `OMEGA_PRIME_MEMORY_BACKEND` | Selects which memory backend serves recall and writes. |
| `OMEGA_PRIME_MEMORY_DIR` | Selects the local memory store directory. |
| `OMEGA_PRIME_OMP_ALLOW_CHATGPT` | Enables the ChatGPT plan in engine model routing. |
| `OMEGA_PRIME_OMP_ALLOW_CURSOR` | Enables the Cursor plan in engine model routing. |
| `OMEGA_PRIME_OMP_ALLOW_XAI` | Enables the xAI plan in engine model routing. |
| `OMEGA_PRIME_OMP_ALLOW_ZAI` | Enables the Z.ai plan in engine model routing. |
| `OMEGA_PRIME_OMP_BACKEND` | Selects the omp engine backend; omp-sandbox routes engine stages through the omp-sandbox wrapper instead of bwrap. |
| `OMEGA_PRIME_OMP_BIN` | Selects the omp executable used by the engine. |
| `OMEGA_PRIME_OMP_HOME` | Selects the omp configuration home directory. |
| `OMEGA_PRIME_OMP_MODEL_ANTHROPIC` | Overrides the default model for the Anthropic engine plan. |
| `OMEGA_PRIME_OMP_MODEL_ANTHROPIC_EXECUTE` | Overrides the execution-stage Anthropic model. |
| `OMEGA_PRIME_OMP_MODEL_ANTHROPIC_PLAN` | Overrides the planning-stage Anthropic model. |
| `OMEGA_PRIME_OMP_MODEL_CHATGPT` | Overrides the default model for the ChatGPT engine plan. |
| `OMEGA_PRIME_OMP_MODEL_CHATGPT_EXECUTE` | Overrides the execution-stage ChatGPT model. |
| `OMEGA_PRIME_OMP_MODEL_CHATGPT_PLAN` | Overrides the planning-stage ChatGPT model. |
| `OMEGA_PRIME_OMP_MODEL_CURSOR` | Overrides the default model for the Cursor engine plan. |
| `OMEGA_PRIME_OMP_MODEL_CURSOR_EXECUTE` | Overrides the execution-stage Cursor model. |
| `OMEGA_PRIME_OMP_MODEL_CURSOR_PLAN` | Overrides the planning-stage Cursor model. |
| `OMEGA_PRIME_OMP_MODEL_MUSE` | Overrides the default model for the Muse engine plan. |
| `OMEGA_PRIME_OMP_MODEL_MUSE_EXECUTE` | Overrides the execution-stage Muse model. |
| `OMEGA_PRIME_OMP_MODEL_MUSE_PLAN` | Overrides the planning-stage Muse model. |
| `OMEGA_PRIME_OMP_MODEL_XAI` | Overrides the default model for the xAI engine plan. |
| `OMEGA_PRIME_OMP_MODEL_XAI_EXECUTE` | Overrides the execution-stage xAI model. |
| `OMEGA_PRIME_OMP_MODEL_XAI_PLAN` | Overrides the planning-stage xAI model. |
| `OMEGA_PRIME_OMP_MODEL_ZAI` | Overrides the default model for the Z.ai engine plan. |
| `OMEGA_PRIME_OMP_MODEL_ZAI_EXECUTE` | Overrides the execution-stage Z.ai model. |
| `OMEGA_PRIME_OMP_MODEL_ZAI_PLAN` | Overrides the planning-stage Z.ai model. |
| `OMEGA_PRIME_OMP_SANDBOX_ANDA` | Selects the omp-sandbox-anda wrapper executable used by the omp-sandbox engine backend. |
| `OMEGA_PRIME_OMP_SANDBOX_WITHOUT_TOOLS` | Accepts, when set exactly to 1, that omp-sandbox engine stages run without Omega Prime's MCP tools and skills; the backend refuses readiness and runs otherwise. |
| `OMEGA_PRIME_PACKS_JSON` | Selects the configured tool-pack description file. |
| `OMEGA_PRIME_PACKS_JSON_FILE` | Names a protected file containing the tool-pack description setting. |
| `OMEGA_PRIME_PACK_API_BASES_JSON` | Selects the tool-pack API base configuration. |
| `OMEGA_PRIME_PACK_API_BASES_JSON_FILE` | Names a protected file containing the tool-pack API base configuration. |
| `OMEGA_PRIME_PLUGINS` | Opts in to loading trusted local Omega Prime plugins when set exactly to 1. |
| `OMEGA_PRIME_PRIME_AUTONOMOUS_ENABLED` | Enables the autonomous Prime capability family. |
| `OMEGA_PRIME_PRIME_GOALS_ENABLED` | Enables the goals Prime capability family. |
| `OMEGA_PRIME_PRIME_HARNESS_ENABLED` | Enables the harness Prime capability family. |
| `OMEGA_PRIME_PRIME_HEARTBEAT_ENABLED` | Enables the heartbeat Prime capability family. |
| `OMEGA_PRIME_PRIME_KERNEL_ENABLED` | Enables the kernel Prime capability family. |
| `OMEGA_PRIME_PRIME_MESSAGING_ENABLED` | Enables the messaging Prime capability family. |
| `OMEGA_PRIME_PRIME_RLM_ENABLED` | Enables the RLM Prime capability family. |
| `OMEGA_PRIME_QUOTAS_DOCUMENT` | Selects the quota configuration document. |
| `OMEGA_PRIME_QUOTAS_MODE` | Selects report, soft, or hard quota enforcement behavior. |
| `OMEGA_PRIME_RAILWAY_PROJECTS` | Restricts Railway status and log operations to named projects. |
| `OMEGA_PRIME_RAILWAY_PROJECTS_FILE` | Names a protected file containing the Railway project restriction setting. |
| `OMEGA_PRIME_REDTEAM_AUTO_PIN_BUMP` | Enables release-watch initiated pin-bump processing. |
| `OMEGA_PRIME_REDTEAM_COVERAGE_ALERT_THRESHOLD` | Sets the red-team pass-rate threshold that triggers a coverage alert. |
| `OMEGA_PRIME_REDTEAM_ENABLED` | Enables the red-team capability. |
| `OMEGA_PRIME_REDTEAM_FINDINGS_SYNC_ENABLED` | Enables red-team findings synchronization to a tracker. |
| `OMEGA_PRIME_REDTEAM_FINDINGS_SYNC_LINEAR_TEAM_ID` | Selects the Linear team receiving red-team findings. |
| `OMEGA_PRIME_REDTEAM_FINDINGS_SYNC_REPO` | Selects the repository receiving synchronized red-team findings. |
| `OMEGA_PRIME_REDTEAM_FINDINGS_SYNC_SLACK_WEBHOOK_URL` | Selects the Slack webhook for findings synchronization. |
| `OMEGA_PRIME_REDTEAM_FINDINGS_SYNC_TEAMS_WEBHOOK_URL` | Selects the Teams webhook for findings synchronization. |
| `OMEGA_PRIME_REDTEAM_FINDINGS_SYNC_TRACKER` | Selects the tracker backend for red-team findings synchronization. |
| `OMEGA_PRIME_REDTEAM_FINDINGS_SYNC_WEBHOOK_SIGNING_SECRET` | Provides the active HMAC key for generic red-team webhook signatures. |
| `OMEGA_PRIME_REDTEAM_FINDINGS_SYNC_WEBHOOK_SIGNING_SECRET_PREVIOUS` | Provides the prior HMAC key during webhook signing-key rotation. |
| `OMEGA_PRIME_REDTEAM_FINDINGS_SYNC_WEBHOOK_URL` | Selects the generic webhook endpoint for findings synchronization. |
| `OMEGA_PRIME_REDTEAM_GATEWAY_URL` | Selects the red-team gateway endpoint. |
| `OMEGA_PRIME_REDTEAM_KILL` | Activates the red-team kill switch. |
| `OMEGA_PRIME_REDTEAM_REPORTS_DIR` | Selects the red-team engagement report output directory. |
| `OMEGA_PRIME_REDTEAM_ROE_FILE` | Selects the signed red-team Rules of Engagement artifact. |
| `OMEGA_PRIME_REDTEAM_ROE_FILES` | Selects comma-separated red-team Rules of Engagement artifacts. |
| `OMEGA_PRIME_REDTEAM_ROE_KEY` | Provides the detached HMAC key for Rules of Engagement verification. |
| `OMEGA_PRIME_REDTEAM_ROE_KEY_FILE` | Selects a file containing the Rules of Engagement verification key. |
| `OMEGA_PRIME_REDTEAM_ROE_REQUIRED` | Requires Rules of Engagement authorization for red-team operations. |
| `OMEGA_PRIME_ROTATION_ENABLED` | Enables scheduled credential rotation. |
| `OMEGA_PRIME_ROTATION_OVERLAP_HOURS` | Sets the overlap period for scheduled credential rotation. |
| `OMEGA_PRIME_SANDBOX_ENABLED` | Enables sandboxed execution. |
| `OMEGA_PRIME_SANDBOX_POLICY` | Selects the generated sandbox policy file. |
| `OMEGA_PRIME_SANDBOX_SCOPE` | Selects which execution phases the sandbox governs. |
| `OMEGA_PRIME_SIDECAR_REPORTS_DIR` | Selects the red-team sidecar reports directory. |
| `OMEGA_PRIME_SOLO` | Turns solo mode on or off for the MCP tool registry; defaults on for the Omega Prime bot. |
| `OMEGA_PRIME_STATE_DIR` | Selects persistent state for Omega Prime integrations and engine jobs. |
| `OMEGA_PRIME_STATE_DIR_FILE` | Names a protected file containing the Omega Prime state directory setting. |
| `OMEGA_PRIME_SWEEP_MENTIONS` | Controls mention processing during scheduled sweeps. |
| `OMEGA_PRIME_TASKS_FILE` | Overrides the Command Center tasks.json that sandbox lifecycle events update. |
| `OMEGA_PRIME_TASKS_PATH` | Path of the dashboard tasks.json an ultrathink turn reports into, so its engine run gets a visible task row and waiting_on_ove questions; unset means the run is untracked. |
| `OMEGA_PRIME_TASK_ID` | Id of the tasks.json row an ultrathink turn's engine run updates; used together with OMEGA_PRIME_TASKS_PATH. |
| `OMEGA_PRIME_TELEMETRY_OTLP_ENABLED` | Enables OpenTelemetry OTLP export. |
| `OMEGA_PRIME_TELEMETRY_OTLP_ENDPOINT` | Selects the OTLP telemetry push endpoint. |
| `OMEGA_PRIME_TELEMETRY_OTLP_INTERVAL_SECONDS` | Sets the OTLP telemetry export interval. |
| `OMEGA_PRIME_WORK_ROOT` | Selects the workspace root used by Omega Prime operations. |
| `OMEGA_PRIME_WORK_ROOT_FILE` | Names a protected file containing the Omega Prime workspace root. |
| `OMP_SANDBOX_OPENSHELL` | Overrides the OpenShell CLI binary used by the sandbox-control tools. |
| `OMP_SANDBOX_PODMAN` | Overrides the Podman binary used for sandbox leftover checks. |
| `OMP_SANDBOX_PODMAN_IMAGE` | Selects the sandbox image the sandbox-control tools create from. |
| `OMP_SANDBOX_POLICY` | Overrides the OpenShell policy file the sandbox-control tools apply. |
| `OMP_SANDBOX_ROOT` | Locates the omp-sandbox checkout whose Podman sandbox policy the sandbox-control tools apply. |
| `OMP_SANDBOX_WORKSPACE_ROOTS` | Lists the allowlisted roots a job worktree may live under for the omp-sandbox backend. |
| `OPENAI_API_KEY` | Authenticates OpenAI API requests. |
| `OPENAI_API_KEY_FILE` | Names a protected file containing the OpenAI API credential. |
| `OPENCODE_API_KEY` | Authenticates OpenCode provider requests. |
| `OPENCODE_API_KEY_FILE` | Names a protected file supplying OPENCODE_API_KEY: Authenticates OpenCode provider requests. |
| `OPENROUTER_API_KEY` | Authenticates OpenRouter API requests. |
| `OPENROUTER_API_KEY_FILE` | Names a protected file supplying OPENROUTER_API_KEY: Authenticates OpenRouter API requests. |
| `OPENSHELL_GATEWAY` | Selects the OpenShell gateway name used by the sandbox-control tools. |
| `OPENSHELL_GATEWAY_ENDPOINT` | Selects a direct OpenShell gateway endpoint for the sandbox-control tools. |
| `P46_TEST_DATA` | Selects a temporary directory for the browser egress resolver-profile verification. |
| `PATH` | Provides executable search paths to child processes. |
| `PATH_FILE` | Forwarded file-name counterpart for the child-process executable search path. |
| `PI_CODING_AGENT_DIR` | Sets the pi coding agent data directory in the managed child environment. |
| `PLAY_CONSOLE_TOKEN` | Authenticates Google Play Console operations. |
| `PLAY_CONSOLE_TOKEN_FILE` | Names a protected file containing the Play Console credential. |
| `PRIME_API_KEY` | Authenticates Prime provider requests. |
| `PRIME_API_KEY_FILE` | Names a protected file supplying PRIME_API_KEY: Authenticates Prime provider requests. |
| `PYTHONHOME` | Selects the Python runtime prefix inherited by child processes. |
| `PYTHONHOME_FILE` | Forwarded file-name counterpart for the child-process Python home. |
| `PYTHONPATH` | Sets import search paths inherited by child processes. |
| `PYTHONPATH_FILE` | Forwarded file-name counterpart for the child-process Python import path. |
| `RAILWAY_DEPLOYMENT_DRAINING_SECONDS` | Set by Railway (railway.toml drainingSeconds): the SIGTERM-to-SIGKILL window on redeploy; the Desktop runner agent lets running jobs finish within it minus a 30 s stop margin (0 or unset stops them at once). |
| `RAILWAY_TOKEN` | Authenticates Railway project status and log operations. |
| `RAILWAY_TOKEN_FILE` | Names a protected file containing the Railway credential. |
| `RUNNER_TEMP` | Directory for ephemeral eventstream IT ownership and TLS material. |
| `SUBSTRATE_BRIDGE_HELPER` | Names the Substrate connector helper the bridge client shells out to; "1"/"default" select the installed default location. |
| `SUBSTRATE_TOKEN` | Authenticates requests to the Substrate service. |
| `SUBSTRATE_TOKEN_FILE` | Names a protected file containing the Substrate credential. |
| `SUBSTRATE_TOKEN_GROK_BOT` | Authenticates Grokbot requests to the Substrate service. |
| `SUBSTRATE_TOKEN_GROK_BOT_FILE` | Names a protected file containing the Grokbot Substrate credential. |
| `SUBSTRATE_URL` | Selects the Substrate service endpoint. |
| `SUBSTRATE_URL_FILE` | Names a protected file containing the Substrate endpoint setting. |
| `SWARM_ROOT` | Selects the agent-swarm checkout whose orch_plan/orch_status scripts the swarm bridge shells to. |
| `T3MP3ST_BEARER_TOKEN` | Authenticates requests to the T3MP3ST gateway. |
| `T3MP3ST_BEARER_TOKEN_FILE` | Names a protected file containing the T3MP3ST gateway credential. |
| `TELEGRAM_BOT_TOKEN` | Authenticates the Telegram connector. |
| `TELEGRAM_BOT_TOKEN_FILE` | Names a protected file containing the Telegram credential. |
| `TERM` | Selects the terminal type inherited by child processes. |
| `TERM_FILE` | Forwarded file-name counterpart for the child-process terminal type. |
| `TMPDIR` | Selects the temporary directory inherited by child processes. |
| `TMPDIR_FILE` | Forwarded file-name counterpart for the child-process temporary directory. |
| `ULTRATHINK_LOOP_STATE_DIR` | Selects the directory holding Ultrathink planning-loop state files read by the session read tools. |
| `ULTRATHINK_ROOT` | Selects the ultrathink integration root directory. |
| `ULTRATHINK_ROOT_FILE` | Names a protected file containing the ultrathink integration root. |
| `ULTRATHINK_SHIP` | Enables ultrathink ship writes only for the exact values 1 and true. |
| `ULTRATHINK_SHIP_FILE` | Names a protected file supplying ULTRATHINK_SHIP: Enables ultrathink ship writes only for the exact values 1 and true. |
| `ULTRATHINK_STATE_DIR` | Selects persistent state for the ultrathink integration. |
| `USER` | Identifies the host user inherited by child processes. |
| `USER_FILE` | Forwarded file-name counterpart for the child-process user name. |
| `VERCEL_TOKEN` | Authenticates Vercel operations. |
| `VERCEL_TOKEN_FILE` | Names a protected file containing the Vercel credential. |
| `VIRTUAL_ENV` | Selects the Python virtual environment inherited by child processes. |
| `VIRTUAL_ENV_FILE` | Forwarded file-name counterpart for the child-process virtual environment. |
| `XAI_API_KEY` | Authenticates xAI API requests. |
| `XAI_API_KEY_FILE` | Names a protected file containing the xAI provider credential. |
| `XDG_CONFIG_HOME` | Selects the XDG configuration directory. |
| `XDG_DATA_HOME` | Selects the XDG data directory inherited by the OpenShell CLI. |
| `XDG_RUNTIME_DIR` | Selects the XDG runtime directory used by host processes. |
| `XDG_RUNTIME_DIR_FILE` | Forwarded file-name counterpart for the XDG runtime directory. |
| `XDG_STATE_HOME` | Selects the XDG state directory. |
| `XIAOMI_API_KEY` | Authenticates Xiaomi API requests. |
| `XIAOMI_API_KEY_FILE` | Names a protected file supplying XIAOMI_API_KEY: Authenticates Xiaomi API requests. |
| `XIAOMI_TOKEN_PLAN_AMS_API_KEY` | Authenticates Xiaomi Amsterdam token-plan requests. |
| `XIAOMI_TOKEN_PLAN_AMS_API_KEY_FILE` | Names a protected file supplying XIAOMI_TOKEN_PLAN_AMS_API_KEY: Authenticates Xiaomi Amsterdam token-plan requests. |
| `XIAOMI_TOKEN_PLAN_CN_API_KEY` | Authenticates Xiaomi China token-plan requests. |
| `XIAOMI_TOKEN_PLAN_CN_API_KEY_FILE` | Names a protected file supplying XIAOMI_TOKEN_PLAN_CN_API_KEY: Authenticates Xiaomi China token-plan requests. |
| `XIAOMI_TOKEN_PLAN_SGP_API_KEY` | Authenticates Xiaomi Singapore token-plan requests. |
| `XIAOMI_TOKEN_PLAN_SGP_API_KEY_FILE` | Names a protected file supplying XIAOMI_TOKEN_PLAN_SGP_API_KEY: Authenticates Xiaomi Singapore token-plan requests. |
| `X_API_TOKEN` | Authenticates the X connector. |
| `X_API_TOKEN_FILE` | Names a protected file containing the X connector credential. |
| `ZAI_API_KEY` | Authenticates Z.ai provider requests. |
| `ZAI_API_KEY_FILE` | Names a protected file containing the Z.ai provider credential. |
