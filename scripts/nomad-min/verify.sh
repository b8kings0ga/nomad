#!/usr/bin/env bash
# Copyright IBM Corp. 2015, 2026
# SPDX-License-Identifier: BUSL-1.1

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TAGS="hashicorpmetrics release nomad_min"
BANNED_RE='github.com/hashicorp/(consul|vault)|github.com/hashicorp/go-(checkpoint|discover|getter)|prometheus|datadog|circonus|aws-sdk|azure-sdk|cloud.google.com'

cd "${ROOT_DIR}"

verify_tmp="$(mktemp -d "${TMPDIR:-/tmp}/nomad-min-verify.XXXXXX")"
trap 'rm -rf "${verify_tmp}"' EXIT

echo '==> Checking patch formatting'
git diff --check

echo '==> Compiling the ordinary build'
CGO_ENABLED=0 go test -run '^$' .

echo '==> Compiling nomad_min'
CGO_ENABLED=0 go test -tags "${TAGS}" -run '^TestMinimal' .

echo '==> Running focused ordinary-build regression tests'
CI=true CGO_ENABLED=1 go test -race ./helper/pool
CI=true CGO_ENABLED=1 go test -race ./helper/pluginutils/loader -timeout=5m
CI=true CGO_ENABLED=1 go test -race ./drivers/docker -run '^TestDriverCapabilitiesAreInstanceScoped$' -timeout=2m
CI=true CGO_ENABLED=0 go test ./drivers/docker -run '^TestDockerDriver_(CreateContainerConfig_Mounts|TransientErrors|ContainerTransientError)$' -timeout=2m
CI=true CGO_ENABLED=0 go test ./client/lib/cgroupslib -run '^TestPartition_' -timeout=2m
CI=true CGO_ENABLED=0 go test ./nomad/drainer -run '^TestDrainingNode_' -timeout=2m
CI=true CGO_ENABLED=0 go test ./client -run '^(TestRPC|TestNodeMeta|TestClient_(HealthyHeartbeatIgnoresRPCSuccess|FailedHeartbeatWakesOnRPCSuccess|HeartbeatNoLeaderBackoff))' -timeout=5m
CI=true CGO_ENABLED=1 go test -race ./client/hoststats -run '^TestHostStatsCollectorConcurrentInitialStats$' -timeout=2m
CI=true CGO_ENABLED=1 go test -race ./client -run '^TestNodeMeta' -count=3 -timeout=2m
CI=true CGO_ENABLED=1 go test -race ./nomad -run '^TestServer_(NodeConnLifecycle|removeNodeConn_differentAddrs)$' -timeout=2m
CI=true CGO_ENABLED=0 go test -tags codegen_generated ./nomad -run '^(TestEncrypter_(SignVerify|SignVerify_Issuer|LoadSave|Upgrade17|TransitConfigFallback)|TestNode_Register_Identity)$' -timeout=3m
CI=true CGO_ENABLED=0 go test ./client -run '^TestNodeIdentity_Get$' -timeout=2m
CI=true CGO_ENABLED=0 go test ./nomad/structs -run '^Test(Mimir|TaskGroup_Validate|Task_Validate_LogConfig)' -timeout=2m
CI=true CGO_ENABLED=0 go test ./nomad -run '^(TestAutopilot_KnownServersAllStates$|TestDrainer_DesiredStopClientRunning_NoDeadline$|TestRPCContext|TestClientEndpoint_ShouldCreateNodeEval|TestCoreScheduler_EvalGC|TestClientEndpoint_UpdateStatus$|TestPlanApply|TestJob_Statuses|TestSearch_PrefixSearch_ACL|TestScalingEndpoint_GetPolicy_ACL|TestHostVolumeEndpoint_CreateRegisterGetDelete)' -timeout=5m
CI=true CGO_ENABLED=0 go test ./scheduler/feasible -run 'TestMimir' -timeout=2m
CI=true CGO_ENABLED=0 go test ./command/agent -run '^TestHTTP_(AllocsListPropagatesCancellation|ReadQueriesPropagateCancellation|UnavailableNodePoolRoutes)$' -timeout=2m
CI=true CGO_ENABLED=0 go test \
  ./nomad/structs/config \
  ./client/serviceregistration \
  ./client/consul \
  ./client/vaultclient \
  ./client/allochealth
CI=true CGO_ENABLED=0 go test ./command -run '^(TestVarPutCommand_(Fails|KeyWarning)|TestPluginStatusCommand_format)' -timeout=2m
CI=true CGO_ENABLED=0 go test \
  ./acl \
  ./client/logmon/logging \
  ./client/lib/proclib \
  ./helper/users \
  ./nomad/state/paginator -timeout=5m
CI=true CGO_ENABLED=0 go test ./client/allocdir -run '^(TestAllocDir_Move|TestDropDirPermissions_Symlink)' -timeout=2m
CI=true CGO_ENABLED=0 go test ./helper/escapingfs -run '^TestChildEscapesParentDir$' -timeout=2m
CI=true CGO_ENABLED=0 go test ./client/logmon -run '^TestLogmon_(Start_rotate|Start_restart_flusheslogs|NewError)$' -timeout=2m
CI=true CGO_ENABLED=0 go test ./client/allocrunner/taskrunner -run '^(TestTaskRunner_(DispatchHook|LogmonHook)|TestIntegrationVaultHookTaskContext$)' -timeout=2m

echo '==> Running focused nomad_min taskrunner regression tests'
CGO_ENABLED=0 go build -tags "${TAGS}" ./client/allocrunner/taskrunner
CI=true CGO_ENABLED=0 go test -tags "${TAGS}" \
  ./client/allocrunner/taskrunner/getter \
  ./client/allocrunner/taskrunner/template

# The integration tests require a Consul executable and are timing-sensitive
# on macOS. Run them only in environments that deliberately provide Consul;
# otherwise retain the ordinary-build compile regression.
if [[ "$(go env GOOS)" == "linux" ]] && command -v consul >/dev/null 2>&1; then
  CI=true CGO_ENABLED=0 go test ./command/agent/consul
else
  CI=true CGO_ENABLED=0 go test -run '^$' ./command/agent/consul
fi

echo '==> Checking the linux/amd64 nomad_min dependency graph'
deps="$(CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go list -tags "${TAGS}" -deps .)"
if grep -Eiq "${BANNED_RE}" <<<"${deps}"; then
  grep -Ei "${BANNED_RE}" <<<"${deps}" >&2
  echo 'nomad_min contains a forbidden dependency' >&2
  exit 1
fi

echo '==> Building linux/amd64 and linux/arm64 nomad_min binaries'
make nomad-min

host_binary="${verify_tmp}/nomad-min-host"
CGO_ENABLED=0 go build -trimpath -ldflags '-s -w' -tags "${TAGS}" -o "${host_binary}" .
profile="$("${host_binary}" version | awk '/^BuildProfile / {print $2}')"
[[ "${profile}" == "nomad_min" ]] || {
  echo "unexpected BuildProfile: ${profile:-missing}" >&2
  exit 1
}

echo '==> Checking the minimal runtime command surface'
if output="$("${host_binary}" job status 2>&1)"; then
  echo 'nomad_min accepted an operator CLI command' >&2
  exit 1
fi
grep -Fq 'nomad_min: unsupported command job' <<<"${output}" || {
  printf '%s\n' "${output}" >&2
  echo 'nomad_min did not report the expected command error' >&2
  exit 1
}
for text in \
  'Create or update an ACL policy' \
  'Interact with deployments' \
  'Dispatch an instance of a parameterized job'; do
  if strings "${host_binary}" | grep -F "${text}" >/dev/null; then
    echo "nomad_min contains removed operator CLI text: ${text}" >&2
    exit 1
  fi
done

echo '==> Checking removed runtime configuration is rejected'
cat >"${verify_tmp}/event-stream.hcl" <<EOF
data_dir = "${verify_tmp}/event-stream-data"
bind_addr = "127.0.0.1"

ports {
  http = 17646
  rpc  = 17647
  serf = 17648
}

advertise {
  http = "127.0.0.1:17646"
  rpc  = "127.0.0.1:17647"
  serf = "127.0.0.1:17648"
}

server {
  enabled             = true
  bootstrap_expect    = 1
  enable_event_broker = true
  event_buffer_size   = 100
}
EOF
if output="$("${host_binary}" agent -config="${verify_tmp}/event-stream.hcl" 2>&1)"; then
  echo 'nomad_min accepted the removed event stream configuration' >&2
  exit 1
fi
grep -Fq 'nomad_min: unsupported feature event stream' <<<"${output}" || {
  printf '%s\n' "${output}" >&2
  echo 'nomad_min did not report the expected event stream error' >&2
  exit 1
}

echo '==> nomad_min verification passed'
