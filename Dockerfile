# syntax=docker/dockerfile:1
#
# Fully encapsulated container -- a.k.a batteries included
#
# Build: docker build -t megatainer .
#
# Dev run (port 80 maps to a random host port):
#   docker run --privileged --name megatainer -p 80 \
#     -e APP_REPO=git@github.com:nickreyntjens/test.git \
#     -e ANTHROPIC_API_KEY=sk-ant-... \
#     megatainer
#   docker port megatainer 80   # find the assigned host port
#
# Prod run (external DB + S3):
#   docker run --privileged --name megatainer -p 80:80 -p 443:443 \
#     -e APP_REPO=... -e ANTHROPIC_API_KEY=... \
#     -e DATABASE_URL=postgresql://user:pass@prod-host:5432/db \
#     -e S3_ENDPOINT=https://s3.amazonaws.com \
#     -e S3_ACCESS_KEY=... -e S3_SECRET_KEY=... -e S3_BUCKET=my-bucket \
#     megatainer

FROM debian:bookworm-slim

# =============================================================================
# 1. Base system tools
# =============================================================================
RUN apt-get update && apt-get install -y --no-install-recommends \
    curl wget gnupg ca-certificates lsb-release git procps gosu \
    && rm -rf /var/lib/apt/lists/*

# =============================================================================
# 2. PostgreSQL 16 (official pgdg repo)
# =============================================================================
RUN curl -fsSL https://www.postgresql.org/media/keys/ACCC4CF8.asc \
       | gpg --dearmor -o /usr/share/keyrings/postgresql.gpg \
    && echo "deb [signed-by=/usr/share/keyrings/postgresql.gpg] \
       https://apt.postgresql.org/pub/repos/apt \
       $(lsb_release -cs)-pgdg main" \
       > /etc/apt/sources.list.d/pgdg.list \
    && apt-get update \
    && apt-get install -y --no-install-recommends postgresql-16 postgresql-client-16 \
    && rm -rf /var/lib/apt/lists/*

# =============================================================================
# 3. Node.js 22 LTS (NodeSource)
# =============================================================================
RUN curl -fsSL https://deb.nodesource.com/setup_22.x | bash - \
    && apt-get install -y --no-install-recommends nodejs \
    && rm -rf /var/lib/apt/lists/*

# =============================================================================
# 4. Docker CE daemon + CLI (Docker-in-Docker)
# =============================================================================
RUN install -m 0755 -d /etc/apt/keyrings \
    && curl -fsSL https://download.docker.com/linux/debian/gpg \
       -o /etc/apt/keyrings/docker.asc \
    && chmod a+r /etc/apt/keyrings/docker.asc \
    && . /etc/os-release \
    && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] \
       https://download.docker.com/linux/debian $VERSION_CODENAME stable" \
       > /etc/apt/sources.list.d/docker.list \
    && apt-get update \
    && apt-get install -y --no-install-recommends docker-ce docker-ce-cli containerd.io \
    && rm -rf /var/lib/apt/lists/*

# =============================================================================
# 5. nginx + Chromium + build tools
# =============================================================================
RUN apt-get update && apt-get install -y --no-install-recommends \
    nginx chromium build-essential python3 \
    && rm -rf /var/lib/apt/lists/*

# =============================================================================
# 6. MinIO server binary
# =============================================================================
RUN curl -fsSL https://dl.min.io/server/minio/release/linux-amd64/minio \
       -o /usr/local/bin/minio \
    && chmod +x /usr/local/bin/minio \
    && mkdir -p /data/minio

# =============================================================================
# 7. Global npm packages: nodemon, Claude Code CLI, pm2
# =============================================================================
RUN npm install -g nodemon @anthropic-ai/claude-code pm2

# =============================================================================
# 8. run_and_die.sh
#    Wraps a service command. If the service exits for any reason,
#    logs a CRITICAL line and kills PID 1 — stopping the container.
#    No silent crashes, no hidden restarts.
# =============================================================================
RUN mkdir -p /wrappers
RUN cat > /wrappers/run_and_die.sh << 'DIEEOF'
#!/bin/bash
# Usage: run_and_die.sh <service_name> <command> [args...]
# Runs the command; on any exit (crash or clean) sends SIGTERM to PID 1
# so the container stops immediately. No silent failures.
#
# Note: kill -9 1 is intentionally omitted — the Linux kernel silently
# drops SIGKILL sent to PID 1 within the same PID namespace, even with
# --privileged. SIGTERM is sufficient because bash (PID 1) has a trap.
SERVICE_NAME="$1"
shift
"$@"
EXIT_CODE=$?
MSG="[$(date -Iseconds)] CRITICAL: Service '${SERVICE_NAME}' exited with code ${EXIT_CODE}. Killing container."
echo "$MSG" | tee -a /var/log/fatal_crash.log
kill -SIGTERM 1
DIEEOF
RUN chmod +x /wrappers/run_and_die.sh

# =============================================================================
# 9. nginx configuration
# =============================================================================
RUN cat > /etc/nginx/nginx.conf << 'NGINXEOF'
worker_processes auto;
error_log /var/log/nginx/error.log warn;
pid /var/run/nginx.pid;

events {
    worker_connections 1024;
}

http {
    include /etc/nginx/mime.types;
    default_type application/octet-stream;
    sendfile on;
    keepalive_timeout 65;
    client_max_body_size 50M;

    server {
        listen 80 default_server;
        server_name _;

        # Claude dev server (strip /claude/ prefix before proxying)
        location /claude/ {
            proxy_pass         http://127.0.0.1:8080/;
            proxy_http_version 1.1;
            proxy_set_header   Host              $host;
            proxy_set_header   X-Real-IP         $remote_addr;
            proxy_set_header   X-Forwarded-For   $proxy_add_x_forwarded_for;
            proxy_read_timeout 600s;
            proxy_send_timeout 600s;
        }

        # Together AI agent server (strip /togetherai/ prefix before proxying)
        location /togetherai {
            proxy_pass         http://127.0.0.1:8081/togetherai;
            proxy_http_version 1.1;
            proxy_set_header   Host              $host;
            proxy_set_header   X-Real-IP         $remote_addr;
            proxy_set_header   X-Forwarded-For   $proxy_add_x_forwarded_for;
            proxy_read_timeout 600s;
            proxy_send_timeout 600s;
        }

        location /togetherai-ui {
            proxy_pass         http://127.0.0.1:8081/togetherai-ui;
            proxy_http_version 1.1;
            proxy_set_header   Host              $host;
            proxy_set_header   X-Real-IP         $remote_addr;
            proxy_set_header   X-Forwarded-For   $proxy_add_x_forwarded_for;
            proxy_read_timeout 120s;
        }

        # Node.js application
        location / {
            proxy_pass         http://127.0.0.1:3000;
            proxy_http_version 1.1;
            proxy_set_header   Upgrade           $http_upgrade;
            proxy_set_header   Connection        "upgrade";
            proxy_set_header   Host              $host;
            proxy_set_header   X-Real-IP         $remote_addr;
            proxy_set_header   X-Forwarded-For   $proxy_add_x_forwarded_for;
            proxy_read_timeout 120s;
        }
    }
}
NGINXEOF

# =============================================================================
# 10. Claude dev server — Express wrapper around the claude CLI
# =============================================================================
RUN mkdir -p /opt/claude-server

RUN cat > /opt/claude-server/package.json << 'PKGJSONEOF'
{
  "name": "claude-server",
  "version": "1.0.0",
  "private": true,
  "main": "server.js",
  "dependencies": {
    "express": "^4.18.0"
  }
}
PKGJSONEOF

RUN cat > /opt/claude-server/server.js << 'SERVEREOF'
'use strict';
const express   = require('express');
const { spawn } = require('child_process');
const fs        = require('fs');

const PORT              = parseInt(process.env.CLAUDE_PORT || '8080', 10);
const ANTHROPIC_API_KEY = process.env.ANTHROPIC_API_KEY || '';

if (!ANTHROPIC_API_KEY) {
  console.warn('[claude-server] WARNING: ANTHROPIC_API_KEY is not set');
}

// Container context prepended to every prompt so Claude knows the environment
const CONTEXT = [
  'You are operating inside a fully encapsulated container (a.k.a batteries included) — a self-contained Docker development environment.',
  '',
  '## Important paths',
  '- /app                       — Node.js application (git repo, watched by nodemon)',
  '- /var/lib/postgresql/data   — PostgreSQL 16 data directory',
  '- /data/minio                — MinIO object storage data',
  '- /var/run/docker.sock       — Docker daemon socket (Docker-in-Docker)',
  '- /opt/claude-server/        — this Claude HTTP server',
  '- /wrappers/run_and_die.sh   — crash wrapper (any service exit kills the container)',
  '- /etc/nginx/nginx.conf      — nginx configuration',
  '- /start.sh                  — container entrypoint / bootstrap script',
  '- /var/log/fatal_crash.log   — crash log',
  '',
  '## Internal services and ports',
  '- PostgreSQL 16  → localhost:5432  (user=postgres, password=postgres)',
  '- MinIO API      → localhost:9000  (MINIO_ROOT_USER=minioadmin, MINIO_ROOT_PASSWORD=minioadmin)',
  '- MinIO console  → localhost:9001',
  '- nginx          → localhost:80    (proxies / → Node app, /claude/ → this server)',
  '- Node.js app    → localhost:3000  (nodemon, auto-restarts on /app file changes)',
  '- Claude server  → localhost:8080  (this process)',
  '',
  '## App env vars (available to the Node.js app)',
  '- DATABASE_URL     dev default: postgresql://postgres:postgres@localhost:5432/postgres',
  '- S3_ENDPOINT      dev default: http://localhost:9000',
  '- S3_ACCESS_KEY    dev default: minioadmin',
  '- S3_SECRET_KEY    dev default: minioadmin',
  '- S3_BUCKET        dev default: default',
  '',
  '## Self-modification capabilities',
  '- Edit files in /app → nodemon detects changes and restarts the Node.js app automatically',
  '- Run: git -C /app add -A && git -C /app commit -m "message"  to persist changes',
  '- Docker commands work normally (Docker-in-Docker daemon is running)',
  '- npm install, psql, and other CLI tools are available',
].join('\n');

function runClaude(prompt, cwd) {
  return new Promise((resolve, reject) => {
    const fullPrompt = CONTEXT + '\n\n---\n\n' + prompt;
    // Run claude as non-root (required for --dangerously-skip-permissions)
    const proc = spawn('gosu', ['appuser', 'claude', '--dangerously-skip-permissions', '-p', fullPrompt], {
      cwd:   cwd || '/app',
      env:   { ...process.env, ANTHROPIC_API_KEY, HOME: '/home/appuser' },
      stdio: ['ignore', 'pipe', 'pipe'],
    });
    let stdout = '';
    let stderr = '';
    proc.stdout.on('data', (chunk) => { stdout += chunk.toString(); });
    proc.stderr.on('data', (chunk) => { stderr += chunk.toString(); });
    proc.on('close', (code) => resolve({ output: stdout, stderr, exitCode: code }));
    proc.on('error', reject);
  });
}

const app = express();
app.use(express.json({ limit: '10mb' }));

app.get('/health', (_req, res) => {
  res.json({ status: 'ok', port: PORT });
});

app.post('/run', async (req, res) => {
  const { prompt, cwd } = req.body || {};
  if (!prompt || typeof prompt !== 'string') {
    return res.status(400).json({ error: 'prompt (string) is required' });
  }
  const resolvedCwd = (cwd && fs.existsSync(cwd)) ? cwd : '/app';
  try {
    const result = await runClaude(prompt, resolvedCwd);
    res.json({ ...result, cwd: resolvedCwd });
  } catch (err) {
    res.status(500).json({ error: err.message });
  }
});

app.listen(PORT, '0.0.0.0', () => {
  console.log(`[claude-server] Listening on port ${PORT}`);
  console.log(`[claude-server] ANTHROPIC_API_KEY: ${ANTHROPIC_API_KEY ? 'SET' : 'NOT SET'}`);
});
SERVEREOF

RUN npm install --prefix /opt/claude-server

# =============================================================================
# 11. Together AI agent server — standalone Express server on port 8081
#     Separate from the main app so nodemon reloads don't kill in-flight requests.
# =============================================================================
RUN mkdir -p /opt/togetherai-server

RUN cat > /opt/togetherai-server/server.js << 'TSEOF'
// Standalone Together AI agent server — port 8081
const express = require('/app/node_modules/express');
const { execSync } = require('child_process');
const OpenAI = require('/app/node_modules/openai');

const PORT = parseInt(process.env.TOGETHERAI_PORT || '8081', 10);

const togetherClient = new OpenAI({
  baseURL: 'https://api.together.xyz/v1',
  apiKey: process.env.TOGETHER_AI_API_KEY || 'placeholder',
});

const togetherTools = [
  {
    type: 'function',
    function: {
      name: 'execute_bash',
      description: 'Run a bash command on the container and return stdout+stderr. Use this for every action. When the task is complete, run: echo "TASK_COMPLETE: your summary here"',
      parameters: {
        type: 'object',
        properties: { command: { type: 'string' } },
        required: ['command']
      }
    }
  }
];

const TOGETHER_CONTEXT = 'You are an autonomous bash agent running inside a Docker container. Use execute_bash for every action.\n\nCRITICAL RULES:\n- NEVER run "node /app/index.js" or "node /app/server.js" directly - the app is ALREADY running on port 3000. Starting it again will crash it with EADDRINUSE.\n- NEVER create background processes or new servers.\n- To verify syntax: node --check /app/index.js\n- To test a route: sleep 3 && curl -s http://localhost:3000/route (sleep first, nodemon needs time to reload)\n- To insert code into index.js: write a Python or Node one-liner that inserts before the app.listen line\n- When the task is fully done and verified, signal completion with: echo "TASK_COMPLETE: your summary"\n\nEnvironment:\n- Express app ALREADY running on localhost:3000, file is /app/index.js\n- nodemon auto-reloads when index.js changes (takes 2-3 seconds)\n- PostgreSQL at localhost:5432 (postgres/postgres), MinIO at localhost:9000 (minioadmin/minioadmin)\n- Git: git -C /app add -A && git -C /app commit -m "msg"';

const app = express();
app.use(express.json({ limit: '10mb' }));

app.get('/health', (_req, res) => res.json({ status: 'ok' }));

app.post('/togetherai', async (req, res) => {
  const { prompt, cwd: reqCwd } = req.body || {};
  if (!prompt) return res.status(400).json({ error: 'prompt is required' });
  const resolvedCwd = reqCwd || '/app';
  const messages = [
    { role: 'system', content: TOGETHER_CONTEXT },
    { role: 'user', content: prompt }
  ];
  let iterations = 0;
  const maxIterations = 20;
  try {
    while (iterations < maxIterations) {
      iterations++;
      const completion = await togetherClient.chat.completions.create({
        model: 'deepseek-ai/DeepSeek-V4-Pro',
        messages,
        tools: togetherTools,
        tool_choice: { type: 'function', function: { name: 'execute_bash' } },
      });
      const choice = completion.choices[0];
      const msg = choice.message;
      messages.push(msg);
      if (msg.tool_calls && msg.tool_calls.length > 0) {
        for (const tc of msg.tool_calls) {
          let cmdResult;
          try {
            const { command } = JSON.parse(tc.function.arguments);
            console.log('[togetherai] execute_bash:', command);
            cmdResult = execSync(command, { cwd: resolvedCwd, timeout: 30000, encoding: 'utf8' });
          } catch (e) {
            cmdResult = (e.stdout || '') + (e.stderr || '') + e.message;
          }
          const resultStr = String(cmdResult);
          messages.push({ role: 'tool', tool_call_id: tc.id, content: resultStr });
          const match = resultStr.match(/^TASK_COMPLETE:\s*(.+)/m);
          if (match && iterations >= 3) {
            console.log('[togetherai] task complete after', iterations, 'iterations');
            return res.json({ output: match[1], iterations });
          }
        }
      } else {
        return res.json({ output: msg.content || '(no response)', iterations });
      }
    }
    return res.json({ output: 'Max iterations reached', iterations });
  } catch (err) {
    return res.status(500).json({ error: err.message });
  }
});

app.get('/togetherai-ui', (_req, res) => {
  res.type('html').send(`<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8">
<title>Together AI Agent</title>
<style>
  * { box-sizing: border-box; }
  html, body { margin: 0; padding: 0; height: 100%; background: #1e1e2e; color: #e4e4e7; font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, Helvetica, Arial, sans-serif; font-size: 15px; line-height: 1.5; }
  .layout { min-height: 100%; display: flex; flex-direction: column; padding: 24px; max-width: 1100px; margin: 0 auto; }
  header { padding: 16px 0 24px; border-bottom: 1px solid #313244; margin-bottom: 24px; }
  header h1 { margin: 0; font-size: 28px; font-weight: 600; color: #cdd6f4; }
  label { display: block; font-weight: 600; margin-bottom: 8px; color: #cdd6f4; }
  textarea { width: 100%; min-height: 220px; padding: 12px; background: #181825; color: #e4e4e7; border: 1px solid #313244; border-radius: 6px; font-family: ui-monospace, "SF Mono", Menlo, Consolas, monospace; font-size: 14px; resize: vertical; }
  textarea:focus { outline: none; border-color: #a6e3a1; }
  .controls { display: flex; align-items: center; gap: 12px; margin-top: 12px; }
  button { background: #a6e3a1; color: #11111b; border: none; padding: 10px 20px; font-size: 15px; font-weight: 600; border-radius: 6px; cursor: pointer; }
  button:hover:not(:disabled) { background: #94e2d5; }
  button:disabled { opacity: 0.6; cursor: not-allowed; }
  .spinner { display: none; width: 18px; height: 18px; border: 3px solid #313244; border-top-color: #a6e3a1; border-radius: 50%; animation: spin 0.8s linear infinite; }
  .spinner.active { display: inline-block; }
  @keyframes spin { to { transform: rotate(360deg); } }
  .output { margin-top: 24px; }
  pre { background: #181825; border: 1px solid #313244; border-radius: 6px; padding: 16px; min-height: 120px; margin: 0; white-space: pre-wrap; word-wrap: break-word; font-family: ui-monospace, "SF Mono", Menlo, Consolas, monospace; font-size: 14px; color: #cdd6f4; }
</style>
</head>
<body>
<div class="layout">
  <header>
    <h1>Together AI Agent</h1>
    <p style="margin: 8px 0 0; color: #6c7086;">DeepSeek-V4-Pro via Together AI</p>
  </header>
  <label for="instruction">Instruction</label>
  <textarea id="instruction" placeholder="Type your instruction for the Together AI agent..."></textarea>
  <div class="controls">
    <button id="submit">Submit</button>
    <div id="spinner" class="spinner"></div>
  </div>
  <div class="output">
    <label>Response</label>
    <pre id="output"></pre>
  </div>
</div>
<script>
  const button = document.getElementById("submit");
  const spinner = document.getElementById("spinner");
  const output = document.getElementById("output");
  const instruction = document.getElementById("instruction");
  button.addEventListener("click", async () => {
    const text = instruction.value.trim();
    if (!text) return;
    button.disabled = true;
    spinner.classList.add("active");
    output.textContent = "";
    try {
      const res = await fetch("/togetherai", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ prompt: text }) });
      const contentType = res.headers.get("content-type") || "";
      const body = contentType.includes("application/json") ? JSON.stringify(await res.json(), null, 2) : await res.text();
      output.textContent = body;
    } catch (err) {
      output.textContent = "Error: " + (err && err.message ? err.message : String(err));
    } finally {
      button.disabled = false;
      spinner.classList.remove("active");
    }
  });
</script>
</body>
</html>`);
});

app.listen(PORT, () => console.log('Together AI server listening on port ' + PORT));
TSEOF

# =============================================================================
# 12. start.sh — container entrypoint
#     Bootstraps PostgreSQL, clones the app repo, detects entry point,
#     starts all services via pm2 (no autorestart), then streams logs.
# =============================================================================
RUN cat > /start.sh << 'STARTEOF'
#!/bin/bash
set -euo pipefail

log() { echo "[start.sh $(date +%T)] $*"; }

# ── Validate required env vars ────────────────────────────────────────────────
: "${APP_REPO:?APP_REPO environment variable is required}"
: "${ANTHROPIC_API_KEY:?ANTHROPIC_API_KEY environment variable is required}"

# ── Export defaults (inherited by pm2 child processes) ────────────────────────
export APP_PORT="${APP_PORT:-3000}"
export PORT="${APP_PORT}"          # standard Node.js PORT convention
export CLAUDE_PORT="${CLAUDE_PORT:-8080}"
export TOGETHERAI_PORT="${TOGETHERAI_PORT:-8081}"
export MINIO_ROOT_USER="${MINIO_ROOT_USER:-minioadmin}"
export MINIO_ROOT_PASSWORD="${MINIO_ROOT_PASSWORD:-minioadmin}"
export DATABASE_URL="${DATABASE_URL:-postgresql://postgres:postgres@localhost:5432/postgres}"
export S3_ENDPOINT="${S3_ENDPOINT:-http://localhost:9000}"
export S3_ACCESS_KEY="${S3_ACCESS_KEY:-minioadmin}"
export S3_SECRET_KEY="${S3_SECRET_KEY:-minioadmin}"
export S3_BUCKET="${S3_BUCKET:-default}"
export PLAYWRIGHT_CHROMIUM_EXECUTABLE_PATH=/usr/bin/chromium
export PATH="/usr/local/bin:$PATH"

# ── PostgreSQL: mount data directory as tmpfs (RAM) ──────────────────────────
log "PostgreSQL: mounting data directory as tmpfs..."
mkdir -p /var/lib/postgresql/data
mount -t tmpfs -o size=512m tmpfs /var/lib/postgresql/data
chown postgres:postgres /var/lib/postgresql/data
chmod 700 /var/lib/postgresql/data

# ── PostgreSQL: initialise data directory on first boot ───────────────────────
log "PostgreSQL: initialising data directory in RAM..."
if [ ! -f /var/lib/postgresql/data/PG_VERSION ]; then
    log "PostgreSQL: running initdb..."
    gosu postgres /usr/lib/postgresql/16/bin/initdb \
        -D /var/lib/postgresql/data \
        --auth-local=trust \
        --auth-host=scram-sha-256

    log "PostgreSQL: starting temporarily to set password..."
    gosu postgres /usr/lib/postgresql/16/bin/pg_ctl \
        -D /var/lib/postgresql/data -w -t 60 start

    gosu postgres psql -c "ALTER USER postgres PASSWORD 'postgres';"

    gosu postgres /usr/lib/postgresql/16/bin/pg_ctl \
        -D /var/lib/postgresql/data -w stop

    echo "host all all 0.0.0.0/0 scram-sha-256" \
        >> /var/lib/postgresql/data/pg_hba.conf

    sed -i "s/^#listen_addresses\s*=.*/listen_addresses = '*'/" \
        /var/lib/postgresql/data/postgresql.conf

    log "PostgreSQL: init complete."
else
    log "PostgreSQL: data directory exists, skipping initdb."
fi

# ── Clone / update the application repo ──────────────────────────────────────
log "App: cloning $APP_REPO..."
if [ -d /app/.git ]; then
    log "App: /app already cloned, pulling latest..."
    git -C /app pull --ff-only || log "App: pull failed, continuing with existing code."
else
    git clone "$APP_REPO" /app
fi

# ── Give appuser ownership of /app so claude can write files there ────────────
chown -R appuser:appuser /app

# ── Install app npm dependencies ──────────────────────────────────────────────
if [ -f /app/package.json ]; then
    log "App: running npm install..."
    npm install --prefix /app
fi

# ── Detect app entry point ────────────────────────────────────────────────────
export APP_ENTRY="${APP_ENTRY:-}"
if [ -z "$APP_ENTRY" ]; then
    for candidate in server.js app.js main.js src/index.js index.js; do
        if [ -f "/app/$candidate" ]; then
            APP_ENTRY="$candidate"
            break
        fi
    done
fi

# ── Write placeholder app if no entry point found ────────────────────────────
if [ -z "$APP_ENTRY" ]; then
    log "App: no entry point found — writing placeholder app."
    APP_ENTRY="index.js"

    cat > /app/package.json << 'PLACEHOLDER_PKG'
{"name":"app","version":"1.0.0","private":true}
PLACEHOLDER_PKG

    cat > /app/index.js << 'PLACEHOLDER_APP'
const http = require('http');
const PORT = process.env.PORT || process.env.APP_PORT || 3000;
http.createServer((_req, res) => {
    res.writeHead(200, { 'Content-Type': 'text/plain' });
    res.end('Fully encapsulated container -- batteries included\nSend prompts to /claude/run to build the real app\n');
}).listen(PORT, () => console.log('Placeholder listening on port ' + PORT));
PLACEHOLDER_APP
fi

log "App: entry point is /app/$APP_ENTRY"

# ── Test nginx config ──────────────────────────────────────────────────────────
log "nginx: testing configuration..."
nginx -t

# ── Start all services (one line per service, bash background + run_and_die) ──
# We use plain bash background jobs instead of pm2 so that:
#   1. There is no pm2 daemon that can silently restart processes.
#   2. kill -SIGTERM 1 reliably reaches bash (PID 1) and the trap below fires.
# pm2 is still installed in the image and can be used manually inside the
# container, but it is NOT the process supervisor here.
#
# Helper: start a service and prefix its output with [name] in docker logs.
run_service() {
    local name="$1"; shift
    /wrappers/run_and_die.sh "$name" "$@" 2>&1 | while IFS= read -r line; do
        printf '[%s] %s\n' "$name" "$line"
    done &
}

export NODE_COMPILE_CACHE=/root/.node_cache

log "Starting all services..."

run_service postgresql gosu postgres \
    /usr/lib/postgresql/16/bin/postgres -D /var/lib/postgresql/data \
        -c fsync=off \
        -c synchronous_commit=off \
        -c full_page_writes=off

run_service minio \
    /usr/local/bin/minio server /data/minio --address :9000 --console-address :9001

run_service dockerd \
    /usr/bin/dockerd --host unix:///var/run/docker.sock --log-level warn \
        --storage-driver="${DOCKER_STORAGE_DRIVER:-vfs}"
# Give every process access to the Docker socket once the daemon is up
until [ -S /var/run/docker.sock ]; do sleep 0.2; done
chmod 666 /var/run/docker.sock

run_service nginx \
    /usr/sbin/nginx -g 'daemon off;'

run_service app \
    /usr/bin/nodemon --watch /app /app/"$APP_ENTRY"

run_service claude-server \
    /usr/bin/node /opt/claude-server/server.js

run_service togetherai-server \
    /usr/bin/node /opt/togetherai-server/server.js

log "All services started. Container is ready."
log "Run 'docker port <container> 80' on the host to find the HTTP port."

# ── SIGTERM trap: any service crash sends SIGTERM here; we exit immediately ────
# Docker then sends SIGKILL to all remaining processes in the container.
# We do NOT call pm2/stop/kill here to avoid recursive signal loops.
trap 'log "SIGTERM received — container exiting."; exit 1' SIGTERM INT

# Wait for all background jobs. The trap makes this interruptible by SIGTERM.
wait
STARTEOF
RUN chmod +x /start.sh

# =============================================================================
# 12. Final setup: directories, permissions, log file
# =============================================================================
RUN mkdir -p /app /var/log/supervisor \
    && touch /var/log/fatal_crash.log \
    && chown -R postgres:postgres /var/lib/postgresql \
    && useradd -m -u 1001 -s /bin/bash appuser \
    && usermod -aG docker appuser \
    && usermod -aG docker root

# =============================================================================
# 13. Environment variable defaults (overridable at docker run time)
# =============================================================================
ENV APP_PORT=3000 \
    CLAUDE_PORT=8080 \
    MINIO_ROOT_USER=minioadmin \
    MINIO_ROOT_PASSWORD=minioadmin \
    DATABASE_URL=postgresql://postgres:postgres@localhost:5432/postgres \
    S3_ENDPOINT=http://localhost:9000 \
    S3_ACCESS_KEY=minioadmin \
    S3_SECRET_KEY=minioadmin \
    S3_BUCKET=default \
    PLAYWRIGHT_CHROMIUM_EXECUTABLE_PATH=/usr/bin/chromium \
    TOGETHER_AI_API_KEY= \
    DOCKER_STORAGE_DRIVER=vfs

# =============================================================================
# 14. Expose HTTP and HTTPS — all other ports are internal
# =============================================================================
EXPOSE 80 443

# =============================================================================
# 15. Entrypoint
# =============================================================================
ENTRYPOINT ["/start.sh"]
