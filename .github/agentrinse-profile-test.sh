#!/bin/bash
set -euo pipefail
export ROOT_DIR="$PWD" SCRIPT_DIR="$PWD"
export PROJECT_DIR="$RUNNER_TEMP/project" PROJECT_PARENT_DIR="$RUNNER_TEMP/project-state"
mkdir -p "$PROJECT_DIR" "$PROJECT_PARENT_DIR" "$RUNNER_TEMP/core"
source lib/env.sh
source lib/config.sh
cp build/docker-entrypoint "$RUNNER_TEMP/core/docker-entrypoint.sh"
cp build/init-firewall build/generate-tools-readme lib/tools-report.sh "$RUNNER_TEMP/core"
sed -e 's/{{PROFILE_INSTALLATIONS}}//' -e 's/{{LABELS}}/LABEL claudebox.type="core"/' build/Dockerfile > "$RUNNER_TEMP/core/Dockerfile"
docker build --build-arg USER_ID="$USER_ID" --build-arg GROUP_ID="$GROUP_ID" --build-arg USERNAME="$DOCKER_USER" --build-arg NODE_VERSION="$NODE_VERSION" --build-arg DELTA_VERSION="$DELTA_VERSION" -t claudebox-core "$RUNNER_TEMP/core"
# Model a cached core image from before libatomic1 was included.
docker tag claudebox-core claudebox-core-current
docker build -t claudebox-core - <<'DOCKERFILE'
FROM claudebox-core-current
USER root
RUN apt-get purge -y libatomic1 && ! dpkg-query -W -f='${Status}' libatomic1 2>/dev/null | grep -qx 'install ok installed'
DOCKERFILE
eval "$(sed -n '/^build_docker_image() {/,/^}$/p' main.sh)"
error() { echo "$*" >&2; exit 1; }
crc32_file() { cksum "$1" | cut -d' ' -f1; }
generate_parent_folder_name() { echo audit-project; }
run_docker_build() { docker build -f "$1" -t audit-project "$2"; }
save_docker_layer_checksums() { :; }
printf '[profiles]\nagentrinse\n' > "$PROJECT_PARENT_DIR/profiles.ini"
build_docker_image
for slot in one two; do
  mkdir -p "$PROJECT_PARENT_DIR/$slot/.claude" "$PROJECT_PARENT_DIR/$slot/.config"
  printf '%s\n' '{"projects":{}}' > "$PROJECT_PARENT_DIR/$slot/.claude.json"
done
mkdir -p "$PROJECT_PARENT_DIR/one/.claude/debug" "$PROJECT_PARENT_DIR/two/.claude/projects"
echo fixture > "$PROJECT_PARENT_DIR/one/.claude/debug/example.txt"
echo fixture > "$PROJECT_PARENT_DIR/two/.claude/projects/example.txt"
run_slot() {
  local slot="$1"
  shift
  docker run --rm --user claude --entrypoint bash -e HOME=/home/claude \
    -v "$PROJECT_PARENT_DIR/$slot/.claude:/home/claude/.claude" \
    -v "$PROJECT_PARENT_DIR/$slot/.claude.json:/home/claude/.claude.json" \
    -v "$PROJECT_PARENT_DIR/$slot/.config:/home/claude/.config" \
    audit-project -c 'source /home/claude/.nvm/nvm.sh && agentrinse "$@"' _ "$@"
}
for slot in one two; do
  run_slot "$slot" audit --providers claude --no-state --json > "$RUNNER_TEMP/$slot.json"
  test ! -e "$PROJECT_PARENT_DIR/$slot/.config/claudebox-state/agentrinse"
  run_slot "$slot" audit --json > "$RUNNER_TEMP/$slot-saved.json"
  audit_id=$(jq -er '.data.auditId' "$RUNNER_TEMP/$slot-saved.json")
  resource_id=$(jq -er 'first(.data.findings[].resource | select(.adapter == "claude") | .id)' "$RUNNER_TEMP/$slot-saved.json")
  test -s "$PROJECT_PARENT_DIR/$slot/.config/claudebox-state/agentrinse/audits/$audit_id.json"
  run_slot "$slot" show resource "$resource_id" --json | jq -e --arg id "$audit_id" '(.data.audit.auditId // .audit.auditId) == $id'
done
jq -e '.status == "ok" and any(.data.findings[]; .resource.kind == "agent-log-store") and all(.data.findings[]; .resource.kind != "agent-session-store")' "$RUNNER_TEMP/one.json"
jq -e '.status == "ok" and any(.data.findings[]; .resource.kind == "agent-session-store") and all(.data.findings[]; .resource.kind != "agent-log-store")' "$RUNNER_TEMP/two.json"
one_audit=$(jq -er '.data.auditId' "$RUNNER_TEMP/one-saved.json")
test ! -e "$PROJECT_PARENT_DIR/two/.config/claudebox-state/agentrinse/audits/$one_audit.json"
