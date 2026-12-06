#!/usr/bin/env bash
# Boots a real Spigot or Paper server in Docker with PermissionsEx installed, drives it
# over RCON with the /pex commands and checks the results. Fails on any check that does
# not match, or on any PermissionsEx stack trace in the server log.
#
# usage: scripts/smoke-test.sh <type> <version> <java-tag> <plugin.jar>
#   type       PAPER, or SPIGOT (built from source with SpigotMC's BuildTools)
#   version    Minecraft version, e.g. 1.8.8, 1.20.6, 26.3
#   java-tag   itzg/minecraft-server image tag: java8, java17, java21, java25, ...
#              Spigot 1.17+ needs a JDK to run BuildTools: java17-jdk, java21-jdk, ...
#
# environment:
#   PLAYER_TEST=1  also join with a headless player (scripts/player-bot) and check that
#                  real in-game permission checks follow grants, revokes and expiries
#   SKIP_SLOW=1    skip the checks that wait for timed groups/permissions to expire
#   KEEP=1         leave the containers running afterwards, for debugging
#   FORCE_CONSOLE=1  send commands through the console pipe, as when RCON is broken
#   SPIGOT_CACHE   directory of Spigot jars built by BuildTools. A cached
#                  spigot_server-<version>.jar skips BuildTools; a fresh build is saved
#                  there once the server has started.
#
# examples:
#   scripts/smoke-test.sh PAPER 1.21.11 java21 target/PermissionsEx-1.23.7.jar
#   PLAYER_TEST=1 scripts/smoke-test.sh SPIGOT 1.8.8 java8 target/PermissionsEx-1.23.7.jar
set -euo pipefail

type="$1"; version="$2"; java="$3"; jar="$4"
name="pex-smoke-$(echo "$type-$version" | tr '.A-Z' '-a-z')-$$"
bot="$name-bot"
network="$name-net"
work="$(mktemp -d)"
script_dir="$(cd "$(dirname "$0")" && pwd)"
pex_dir=/data/plugins/PermissionsEx

cleanup() {
    if [ "${KEEP:-0}" = 1 ]; then
        echo "KEEP=1: leaving containers $name and $bot running"
        return
    fi
    docker rm -f -v "$bot" "$name" >/dev/null 2>&1 || true
    docker network rm "$network" >/dev/null 2>&1 || true
    rm -rf "$work" 2>/dev/null || true
}
trap cleanup EXIT

[ -f "$jar" ] || { echo "FAIL: plugin jar not found: $jar"; exit 1; }

case "$type" in
    PAPER) server=( -e TYPE=PAPER -e VERSION="$version" ); memory=1500M ;;
    # BuildTools runs with the server's heap; newer versions need more than 1500M.
    SPIGOT)
        # BuildTools' Maven reads MAVEN_ARGS (Maven 3.9+): download from Google's mirror
        # of Maven Central, which does not answer parallel CI builds with 429s the way
        # repo.maven.apache.org does.
        server=( -e TYPE=SPIGOT -e VERSION="$version" -e BUILD_FROM_SOURCE=true
                 -e MAVEN_ARGS="-s /pex-maven-settings.xml" )
        memory=2G ;;
    *) echo "unsupported type: $type (PAPER or SPIGOT)"; exit 2 ;;
esac

# Files in /plugins are copied into /data/plugins at startup and owned by the server
# user, which files copied straight into the data directory would not be.
mkdir -p "$work/staging/bStats"
cp "$jar" "$work/staging/"
# Test servers must not report to bStats.
printf 'enabled: false\nserverUuid: "00000000-0000-0000-0000-000000000000"\nlogFailedRequests: false\n' \
    > "$work/staging/bStats/config.yml"

# The data directory is a container volume, fast on every OS unlike bind mounts on
# Windows/macOS. MSYS_NO_PATHCONV stops Git Bash rewriting in-container paths.
MSYS_NO_PATHCONV=1 docker create --name "$name" -i -v /data \
    -e EULA=TRUE "${server[@]}" -e ONLINE_MODE=FALSE -e MEMORY="$memory" \
    -e ENABLE_RCON=true -e RCON_PASSWORD=pex -e LEVEL_TYPE=FLAT -e SPAWN_PROTECTION=0 \
    -e MODE=survival -e DIFFICULTY=peaceful -e ALLOW_NETHER=false \
    -e CREATE_CONSOLE_IN_PIPE=true \
    "itzg/minecraft-server:$java" >/dev/null
docker cp "$work/staging/." "$name:/plugins/"

spigot_jar="spigot_server-$version.jar"
spigot_cached=false
if [ "$type" = SPIGOT ]; then
    cat > "$work/maven-settings.xml" <<'XML'
<settings>
  <mirrors>
    <mirror>
      <id>google-maven-central</id>
      <name>Google mirror of Maven Central</name>
      <url>https://maven-central.storage-download.googleapis.com/maven2/</url>
      <mirrorOf>central</mirrorOf>
    </mirror>
  </mirrors>
</settings>
XML
    docker cp "$work/maven-settings.xml" "$name:/pex-maven-settings.xml"
    if [ -n "${SPIGOT_CACHE:-}" ] && [ -f "$SPIGOT_CACHE/$spigot_jar" ]; then
        echo "Using cached $spigot_jar; skipping BuildTools"
        docker cp "$SPIGOT_CACHE/$spigot_jar" "$name:/data/$spigot_jar"
        spigot_cached=true
    fi
fi

# Under pipefail, `log | grep -q` fails when grep stops reading early (SIGPIPE), so
# greps over the log read all of it: `grep ... >/dev/null`.
log() { docker logs "$name" 2>&1 | sed 's/\x1b\[[0-9;]*m//g'; }
ready='Done \([0-9.,]+s\)!'

spigot_build_log() {
    echo "--- end of BuildTools log ---"
    if docker cp "$name:/data/spigot_build.log" "$work/spigot_build.log" >/dev/null 2>&1; then
        tail -40 "$work/spigot_build.log"
    else
        echo "(no BuildTools log)"
    fi
    echo "---"
}

plugin_log() {
    echo "--- PermissionsEx log lines ---"
    log | grep -aiE 'permissionsex|exception|caused by' | head -80 || true
    echo "--- last server log lines (state: $(docker inspect -f '{{.State.Status}}' "$name")) ---"
    log | grep -av '^\[init\] \.\.\.' | tail -40 || true
    echo "---"
}

# Maven caches a failed download and refuses to retry it until the next day, so a
# BuildTools restart after a 429 fails at once. Clear those markers in the stopped
# container's volume first.
clear_maven_failures() {
    MSYS_NO_PATHCONV=1 docker run --rm --volumes-from "$name" --entrypoint sh "itzg/minecraft-server:$java" -c \
        'find /data/.m2 \( -name "*.lastUpdated" -o -name "resolver-status.properties" \) -delete 2>/dev/null; true' \
        >/dev/null 2>&1 || true
}

# Waits until the server has logged "Done" more than <starts> times.
#   - BuildTools fails now and then (downloads, rate limits): up to two retries, after
#     clearing Maven's cached failures and a randomised pause, so parallel jobs do not
#     retry in step.
#   - Spigot 1.14.4 has hung for good while preparing the spawn area: once the server
#     itself is running, three minutes without a new log line restart it, once.
wait_for_start() { # <previous Done count>
    local build_retries=0 stall_restarted=false lines last_lines=-1 quiet=0 _
    for _ in $(seq 1 600); do  # first boots download or build the server: allow 20 minutes
        [ "$(log | grep -cE "$ready" || true)" -gt "$1" ] && return 0
        if [ "$(docker inspect -f '{{.State.Running}}' "$name")" != "true" ]; then
            if [ "$type" = SPIGOT ] && [ "$build_retries" -lt 2 ]; then
                build_retries=$((build_retries + 1))
                echo "Spigot exited before starting; retry $build_retries of 2"
                spigot_build_log
                clear_maven_failures
                sleep $((30 + RANDOM % 60))
                docker start "$name" >/dev/null
                last_lines=-1; quiet=0
                continue
            fi
            log | tail -50
            [ "$type" = SPIGOT ] && spigot_build_log
            echo "FAIL: server exited during startup"
            exit 1
        fi
        # Stall detection only once Minecraft itself is starting: BuildTools prints its
        # progress as dots on a single line, so its log does not grow line by line.
        if log | grep -E 'Starting minecraft server version' >/dev/null; then
            lines=$(log | wc -l)
            if [ "$lines" = "$last_lines" ]; then
                quiet=$((quiet + 2))
            else
                quiet=0; last_lines=$lines
            fi
            if [ "$quiet" -ge 180 ]; then
                if [ "$stall_restarted" = true ]; then
                    plugin_log
                    echo "FAIL: server stalled during startup twice"
                    exit 1
                fi
                stall_restarted=true
                echo "Server log has not moved for 3 minutes; restarting once"
                log | grep -av '^\[init\] \.\.\.' | tail -10
                docker restart "$name" >/dev/null
                last_lines=-1; quiet=0
            fi
        fi
        sleep 2
    done
    plugin_log
    echo "FAIL: server did not start within 20 minutes"
    exit 1
}

echo "Waiting for $type $version ($java) to start..."
docker start "$name" >/dev/null
wait_for_start 0

# A Spigot built by BuildTools: keep it for the next run.
if [ "$type" = SPIGOT ] && [ "$spigot_cached" = false ] && [ -n "${SPIGOT_CACHE:-}" ]; then
    mkdir -p "$SPIGOT_CACHE"
    if docker cp "$name:/data/$spigot_jar" "$SPIGOT_CACHE/$spigot_jar" >/dev/null 2>&1; then
        echo "Saved $spigot_jar to the Spigot cache"
    else
        echo "note: could not copy $spigot_jar out for the cache"
    fi
fi

if ! log | grep -E '\[PermissionsEx\] Enabling PermissionsEx' >/dev/null \
    || log | grep -E 'Error occurred while enabling PermissionsEx|PermissionsEx could not be enabled' >/dev/null; then
    plugin_log
    echo "FAIL: PermissionsEx did not enable"
    exit 1
fi

# Commands go over RCON. If RCON is unavailable they go to the server console through
# the image's named pipe instead (see wait_for_rcon); replies are then read from the
# server log, which run() reads in either case.
channel=rcon

# Older servers sometimes drop a new RCON connection before it is authenticated; the
# command was never sent then, so sending it again is safe. Output is joined onto one
# line with colour codes removed.
rcon() {
    local output attempt
    if [ "$channel" = console ]; then
        # As the server user, which owns the pipe.
        docker exec --user 1000 "$name" mc-send-to-console "$1" >/dev/null 2>&1 || true
        return 0
    fi
    for attempt in 1 2 3 4 5; do
        output="$(docker exec "$name" rcon-cli --host 127.0.0.1 --port 25575 --password pex "$1" 2>&1 \
            | sed 's/\x1b\[[0-9;]*m//g; s/§.//g' | tr '\n' ' ' | tr -s ' ')" || true
        case "$output" in
            *"Failed to connect to RCON"*|*"connection refused"*) sleep 2 ;;
            *) break ;;
        esac
    done
    printf '%s' "$output"
}

rcon_reachable() {
    local output
    output="$(docker exec "$name" rcon-cli --host 127.0.0.1 --port 25575 --password pex list 2>&1)" || true
    case "$output" in
        *"Failed to connect"*|*"connection refused"*|"") return 1 ;;
        *) return 0 ;;
    esac
}

# Paper and Spigot 1.13-1.14 sometimes log "RCON running" but never listen on the port,
# and restarting does not reliably cure it. PermissionsEx is not involved, so the run
# carries on over the console pipe, and says so.
wait_for_rcon() {
    local _ output tries=30
    [ "${FORCE_CONSOLE:-0}" = 1 ] && tries=0
    for _ in $(seq 1 "$tries"); do
        if rcon_reachable; then
            channel=rcon
            return 0
        fi
        sleep 2
    done
    echo "note: RCON refuses connections; listening TCP sockets (25575 is 63E7):"
    docker exec "$name" sh -c "awk '\$4 == \"0A\" { print \$2 }' /proc/net/tcp /proc/net/tcp6" || true
    channel=console
    output="$(run "list")"
    if printf '%s' "$output" | grep -qE 'players online|There are [0-9]+'; then
        echo "note: continuing over the console pipe instead of RCON"
        return 0
    fi
    plugin_log
    echo "FAIL: neither RCON nor the console pipe reached the server (got: $output)"
    exit 1
}

failures=0
fail() { echo "FAIL $1"; failures=$((failures + 1)); }

# Runs a console command and matches <regex> against its RCON reply plus whatever the
# server logged meanwhile: depending on the server, Adventure delivers PEX's replies
# to the RCON sender or to the console log.
run() { # <command>
    local before _
    before=$(log | wc -l)
    rcon "$1"
    printf ' '
    if [ "$channel" = console ]; then
        # The reply reaches the log only once the server thread has run the command.
        for _ in 1 2 3 4 5 6 7 8 9 10; do
            [ "$(log | wc -l)" -gt "$before" ] && break
            sleep 0.5
        done
        sleep 0.5
    fi
    log | tail -n +"$((before + 1))" | tr '\n' ' '
}

expect() { # <command> <regex>
    local output
    output="$(run "$1")"
    if printf '%s' "$output" | grep -qE -- "$2"; then
        echo "ok   /$1"
    else
        fail "/$1 -> expected /$2/, got:"
        printf '%s\n' "$output" | cut -c1-600 | sed 's/^/       /'
    fi
}

expect_not() { # <command> <regex>
    local output
    output="$(run "$1")"
    if printf '%s' "$output" | grep -qE -- "$2"; then
        fail "/$1 -> did not expect /$2/, got:"
        printf '%s\n' "$output" | cut -c1-600 | sed 's/^/       /'
    else
        echo "ok   /$1 (not /$2/)"
    fi
}

permissions_file() { MSYS_NO_PATHCONV=1 docker exec "$name" cat "$pex_dir/permissions.yml" 2>/dev/null || true; }

# The file backend saves on a background thread, so the file can trail a command by a
# moment: wait up to 10 seconds for it to (not) match.
file_has() { # <regex> <description>
    local _
    for _ in $(seq 1 20); do
        permissions_file | grep -E -- "$1" >/dev/null && { echo "ok   permissions.yml: $2"; return 0; }
        sleep 0.5
    done
    fail "permissions.yml: $2 (no match for /$1/)"
}
file_lacks() { # <regex> <description>
    local _
    for _ in $(seq 1 20); do
        permissions_file | grep -E -- "$1" >/dev/null || { echo "ok   permissions.yml: $2"; return 0; }
        sleep 0.5
    done
    fail "permissions.yml: $2 (still matches /$1/)"
}

# "Player "x" has "node"" when granted; "doesn't have" or "has not been set" otherwise.
has() { printf 'Player "[^"]*" has "%s"' "$1"; }

seconds_since() { echo $(( $(date +%s) - $1 )); }
wait_until() { # <epoch seconds>
    local now
    now=$(date +%s)
    [ "$1" -gt "$now" ] && sleep $(( $1 - now ))
    return 0
}

wait_for_rcon

# Each section uses its own users and groups, so one failure does not cascade.

section() { echo "--- $1 ---"; }

section "groups"
expect "pex backend" "Current backend: .*[Ff]ile"
expect "pex group smoke create" 'Group "smoke" created'
expect "pex group smoke create" 'already exists'
expect "pex group smoke add smoke.node" 'Permission "smoke.node" added to group "smoke"'
expect "pex group smoke add smoke.second" 'added to group "smoke"'
expect "pex group smoke add -smoke.negated" 'added to group "smoke"'
expect "pex group smoke list" 'smoke\.node'
expect "pex groups list" 'smoke'
expect "pex group smoke weight 5" 'has 5 calories'
expect "pex group smoke swap smoke.node smoke.second" 'Permissions swapped'
expect "pex group smoke remove smoke.second" 'Permission "smoke.second" removed from group "smoke"'
expect_not "pex group smoke list" 'smoke\.second'
expect "pex group smoke set group-opt hello" 'Option "group-opt" set'
expect "pex group smoke list" 'group-opt = "hello"'
expect "pex group smoke set group-opt \"\"" 'Option "group-opt" cleared'
expect "pex group smokedel create" 'created'
expect "pex group smokedel delete" 'Group "smokedel" removed'
expect_not "pex groups list" 'smokedel'

section "users"
expect "pex user Alice group add smoke" 'added to group "smoke"'
expect "pex user Alice group list" 'smoke'
expect "pex user Alice" "is a member of"
expect "pex user Alice check smoke.node" "$(has smoke.node)"
expect "pex user Alice check smoke.negated" "doesn't have \"-?smoke.negated\""
expect_not "pex user Alice check never.granted" "$(has never.granted)"
expect "pex user Alice add alice.own" 'Permission "alice.own" added'
expect "pex user Alice check alice.own" "$(has alice.own)"
expect "pex user Alice add alice.second" 'added'
expect "pex user Alice swap alice.own alice.second" 'Permissions swapped'
expect "pex user Alice remove alice.own" 'Permission "alice.own" removed'
expect_not "pex user Alice check alice.own" "$(has alice.own)"
expect "pex users list" '[Aa]lice'
expect "pex group smoke users" '[Aa]lice'
# Membership managed from the group's side.
expect "pex group smoke user add Erin" 'User Erin added to smoke'
expect "pex user Erin check smoke.node" "$(has smoke.node)"
expect "pex group smoke user remove Erin" 'User Erin removed from smoke'
expect_not "pex user Erin check smoke.node" "$(has smoke.node)"
# group set replaces every membership.
expect "pex group smokeother create" 'created'
expect "pex user Erin group add smoke" 'added'
expect "pex user Erin group set smokeother" 'User groups set'
expect "pex user Erin group list" 'smokeother'
expect_not "pex user Erin group list" 'in: .*smoke( |$)'
# Deleting a user drops its own permissions.
expect "pex user Gina add gina.node" 'added'
expect "pex user Gina check gina.node" "$(has gina.node)"
expect "pex user Gina delete" 'removed'
expect_not "pex user Gina check gina.node" "$(has gina.node)"

section "wildcards, regex and negation"
expect "pex group smokewild create" 'created'
expect "pex group smokewild add wild.*" 'added'
expect "pex group smokewild add colour.(red|blue)" 'added'
expect "pex group smokewild add -wild.blocked" 'added'
expect "pex user Hana group add smokewild" 'added'
expect "pex user Hana check wild.anything" 'Player "[^"]*" has "wild\.\*"'
expect "pex user Hana check wild.deep.node" 'Player "[^"]*" has "wild\.\*"'
expect "pex user Hana check wild.blocked" "doesn't have \"-?wild\.blocked\""
expect "pex user Hana check colour.red" 'Player "[^"]*" has "colour\.\(red\|blue\)"'
expect_not "pex user Hana check colour.green" 'Player "[^"]*" has '

section "prefix, suffix and options"
expect "pex group smoke prefix &a[Smoke]" "prefix.*has been set"
expect "pex group smoke suffix &7[S]" "suffix.*has been set"
expect "pex user Alice prefix" '\[Smoke\]'
expect "pex user Alice suffix" '\[S\]'
expect "pex user Alice prefix &c[Own]" "prefix.*has been set"
expect "pex user Alice prefix" '\[Own\]'
expect "pex user Alice prefix \"\"" "prefix"
expect "pex user Alice prefix" '\[Smoke\]'
expect "pex group smoke set smoke-option 42" 'Option "smoke-option" set'
expect "pex user Alice get smoke-option" 'option "smoke-option" = "42"'
expect "pex user Alice set smoke-option 7" 'Option "smoke-option" set'
expect "pex user Alice get smoke-option" 'option "smoke-option" = "7"'
expect "pex group smoke set world-option here world" 'set'
expect "pex user Alice get world-option world" 'option "world-option" = "here"'
expect_not "pex user Alice get world-option world_the_end" '= "here"'

section "inheritance"
expect "pex group smokegrand create" 'created'
expect "pex group smokegrand add grand.node" 'added'
expect "pex group smokeparent create" 'created'
expect "pex group smokeparent add parent.node" 'added'
expect "pex group smokeparent add inherited.denied" 'added'
expect "pex group smokeparent parents set smokegrand" 'inheritance updated'
expect "pex group smoke parents set smokeparent" 'inheritance updated'
expect "pex group smoke parents list" 'smokeparent'
expect "pex user Alice check parent.node" "$(has parent.node)"
expect "pex user Alice check grand.node" "$(has grand.node)"
# A child's negation beats what its parent grants.
expect "pex group smoke add -inherited.denied" 'added'
expect "pex user Alice check inherited.denied" "doesn't have \"-?inherited\.denied\""
expect "pex group smoke parents add smokeother" 'inheritance updated'
expect "pex group smoke parents list" 'smokeother'
expect "pex group smoke parents remove smokeother" 'inheritance updated'
expect_not "pex group smoke parents list" 'smokeother'

section "worlds"
expect "pex group smoke add world.only.node world" 'added'
expect "pex user Alice check world.only.node world" "$(has world.only.node)"
expect_not "pex user Alice check world.only.node world_the_end" "$(has world.only.node)"
expect "pex user Ivy group add smoke world" 'added'
expect "pex user Ivy check smoke.node world" "$(has smoke.node)"
expect_not "pex user Ivy check smoke.node world_the_end" "$(has smoke.node)"
expect "pex world world_the_end inherit world" 'inherits world'
expect "pex world world_the_end" 'inherits'
expect "pex user Alice check world.only.node world_the_end" "$(has world.only.node)"

section "default group"
expect "pex default group" 'Default groups in world'
expect "pex set default group smokewild true" 'is now default'
expect "pex user Jack check wild.anything" 'Player "[^"]*" has "wild\.\*"'
expect "pex set default group smokewild false" 'no longer default'
expect "pex reload" 'reload'
expect_not "pex user Jack check wild.anything" 'Player "[^"]*" has "wild\.\*"'

section "ladders and promotion"
expect "pex group rank1 create" 'created'
expect "pex group rank2 create" 'created'
expect "pex group rank3 create" 'created'
expect "pex group rank1 rank 300 smokeladder" 'rank1 rank is 300'
expect "pex group rank2 rank 200 smokeladder" 'rank2 rank is 200'
expect "pex group rank3 rank 100 smokeladder" 'rank3 rank is 100'
expect "pex group rank2 add rank2.node" 'added'
expect "pex group rank2 rank" "rank2 rank is 200"
expect "pex user Bob group add rank1" 'added'
expect_not "pex user Bob check rank2.node" "$(has rank2.node)"
expect "pex promote Bob smokeladder" 'promoted to rank2'
expect "pex user Bob check rank2.node" "$(has rank2.node)"
expect_not "pex user Bob group list" 'rank1'
expect "pex promote Bob smokeladder" 'promoted to rank3'
expect "pex promote Bob smokeladder" 'Promotion error'
expect "pex demote Bob smokeladder" 'demoted to rank2'
expect "pex demote Bob smokeladder" 'demoted to rank1'
expect "pex demote Bob smokeladder" 'Demotion error'
expect_not "pex user Bob check rank2.node" "$(has rank2.node)"
expect "pex promote Bob smokeladder" 'promoted to rank2'
expect "pex promote NotOnLadder smokeladder" 'Promotion error'

section "timed groups and permissions (scheduled now, checked below)"
expect "pex group timeda create" 'created'
expect "pex group timeda add timeda.node" 'added'
expect "pex group timedb create" 'created'
expect "pex group timedb add timedb.node" 'added'
expect "pex group timedc create" 'created'
expect "pex group timedlong create" 'created'
expect "pex user Kate group add timedc" 'added'
# Group A expires first, group B later: both must expire, which checks that the
# expiry task reschedules itself for a user's next timed group.
expect "pex user Carol group add timeda * 15" 'added to group "timeda"'
file_has 'group-timeda-until' "stores the timeda expiry"
expect "pex user Carol group add timedb * 180" 'added to group "timedb"'
# Everything below expires by about timed_start + 20, except timedb (+ 180): each
# command takes a few seconds, so timedb must outlive everything up to the first wait.
timed_start=$(date +%s)
expect "pex user Carol check timeda.node" "$(has timeda.node)"
expect "pex user Carol check timedb.node" "$(has timedb.node)"
expect "pex user Carol timed add carol.timed 15" 'Timed permission "carol.timed" added'
expect "pex user Carol check carol.timed" "$(has carol.timed)"
expect "pex user Carol timed add carol.world 15s world" 'added'
expect "pex user Carol check carol.world world" "$(has carol.world)"
expect_not "pex user Carol check carol.world nowhere" "$(has carol.world)"
expect "pex group timedc timed add timedc.node 15" 'Timed permission added'
expect "pex user Kate check timedc.node" "$(has timedc.node)"
# Long-lived grants with unit suffixes, which must survive a reload and a restart.
expect "pex user Carol group add timedlong * 1h" 'added'
expect "pex user Carol timed add carol.long 1h" 'added'
file_has 'group-timedlong-until' "stores the timedlong expiry"
until_value="$(permissions_file | grep -oE "group-timedlong-until: '?[0-9]+" | grep -oE '[0-9]+$' | head -1)"
if [ -n "$until_value" ] && [ $((until_value - $(date +%s))) -gt 3500 ] && [ $((until_value - $(date +%s))) -le 3600 ]; then
    echo "ok   1h lifetime stored as about an hour ahead"
else
    fail "group-timedlong-until is '$until_value', expected about now + 3600"
fi
# Removing a timed permission before it expires.
expect "pex user Carol timed add carol.cancel 300" 'added'
expect "pex user Carol timed remove carol.cancel" 'Timed permission "carol.cancel" removed'
expect_not "pex user Carol check carol.cancel" "$(has carol.cancel)"
expect "pex group timedc timed add timedc.cancel 300" 'added'
expect "pex group timedc timed remove timedc.cancel" 'removed'
expect_not "pex user Kate check timedc.cancel" "$(has timedc.cancel)"

section "reload"
expect "pex reload" 'reload'
expect "pex user Alice check smoke.node" "$(has smoke.node)"
expect "pex user Alice check grand.node" "$(has grand.node)"
expect "pex user Alice prefix" '\[Smoke\]'
expect "pex user Bob group list" 'rank2'
expect "pex user Carol group list" 'timedlong'
expect "pex user Carol check carol.long" "$(has carol.long)"
file_has 'smoke\.node' "contains smoke.node"

if [ "${SKIP_SLOW:-0}" != 1 ]; then
    section "timed expiry"
    wait_until $((timed_start + 25))
    expect_not "pex user Carol check timeda.node" "$(has timeda.node)"
    expect_not "pex user Carol group list" 'timeda'
    expect_not "pex user Carol check carol.timed" "$(has carol.timed)"
    expect_not "pex user Carol check carol.world world" "$(has carol.world)"
    expect_not "pex user Kate check timedc.node" "$(has timedc.node)"
    expect "pex user Kate group list" 'timedc'
    expect "pex user Carol check timedb.node" "$(has timedb.node)"
    expect "pex user Carol group list" 'timedlong'
    file_lacks 'group-timeda-until' "timeda expiry removed after it expired"
fi

section "deletion"
expect "pex user Alice group remove smoke" 'removed from group "smoke"'
expect_not "pex user Alice check smoke.node" "$(has smoke.node)"
expect "pex user Ivy group add smokeparent" 'added'
expect "pex user Ivy check parent.node" "$(has parent.node)"
expect "pex group smokeparent delete" 'removed'
expect_not "pex user Ivy check parent.node" "$(has parent.node)"

# PLAYER_TEST=1: a headless player joins and checks that what PEX grants is what the
# server enforces while the player stays online: grants, revokes, wildcards, negation,
# promotion, and timed groups and permissions expiring. Console checks above go
# through PEX's own API; this goes through the server's.
if [ "${PLAYER_TEST:-0}" = 1 ]; then
    section "player"
    docker network create "$network" >/dev/null
    docker network connect --alias mc "$network" "$name"
    # cd inside the container rather than -w /tmp, which Git Bash on Windows rewrites.
    docker create --name "$bot" --network "$network" node:22-alpine \
        sh -c 'cd /tmp && npm install --silent --no-audit --no-fund mineflayer@4 >/dev/null 2>&1 && node bot.js mc' >/dev/null
    docker cp "$script_dir/player-bot/bot.js" "$bot:/tmp/bot.js"
    docker start "$bot" >/dev/null

    for _ in $(seq 1 150); do
        docker logs "$bot" 2>&1 | grep -E 'SPAWNED|KICKED|ERROR|ENDED' >/dev/null && break
        sleep 2
    done

    if ! docker logs "$bot" 2>&1 | grep SPAWNED >/dev/null; then
        docker logs "$bot" 2>&1 | tail -20
        fail "player bot did not join"
    else
        # Runs a command as the player and prints the chat that followed it.
        player() {
            local before
            before=$(docker logs "$bot" 2>&1 | wc -l)
            docker exec "$bot" sh -c "printf '%s\n' '$1' >> /tmp/commands"
            sleep 4
            docker logs "$bot" 2>&1 | tail -n +"$((before + 1))" | grep '^CHAT ' | tr '\n' ' ' || true
        }

        check_player() { # <description> <command> <regex-expected> <regex-forbidden>
            local output
            output="$(player "$2")"
            if printf '%s' "$output" | grep -qE "$3" && ! printf '%s' "$output" | grep -qE "$4"; then
                echo "ok   player: $1"
            else
                fail "player: $1 -> got: $output"
            fi
        }

        # PEX's own command check, and a server-checked command (vanilla /gamemode is
        # minecraft.command.gamemode on 1.13+, bukkit.command.gamemode before).
        pex_allowed='Registered groups'
        pex_denied="don't have enough permissions"
        gm_denied='permission|Unknown|incomplete'
        # 1.8.8 replies "Your game mode has been updated"; later versions "Set own game mode
        # to Creative Mode". A denial on 1.19+ echoes "gamemode creative<--[HERE]", so a
        # bare "creative" is no sign the command ran.
        gm_changed='[Cc]reative [Mm]ode|[Ss]urvival [Mm]ode|game mode has been updated'
        allowed() { check_player "$1" "/pex groups list" "$pex_allowed" "$pex_denied"; }
        denied() { check_player "$1" "/pex groups list" "$pex_denied" "$pex_allowed"; }

        denied "denied /pex groups list without a grant"
        check_player "denied /gamemode without a grant" "/gamemode creative" "$gm_denied" "$gm_changed"

        rcon "pex user PexBot add permissions.manage.groups.list" >/dev/null
        allowed "allowed after a user grant"
        rcon "pex user PexBot remove permissions.manage.groups.list" >/dev/null
        denied "denied after the revoke"

        rcon "pex group playerwild create" >/dev/null
        rcon "pex group playerwild add permissions.manage.groups.*" >/dev/null
        rcon "pex user PexBot group add playerwild" >/dev/null
        allowed "allowed through a group wildcard"
        rcon "pex user PexBot add -permissions.manage.groups.list" >/dev/null
        denied "denied by a user negation over the group wildcard"
        rcon "pex user PexBot remove -permissions.manage.groups.list" >/dev/null
        rcon "pex user PexBot group remove playerwild" >/dev/null
        denied "denied after leaving the group"

        rcon "pex group pllow create" >/dev/null
        rcon "pex group plhigh create" >/dev/null
        rcon "pex group pllow rank 200 playerladder" >/dev/null
        rcon "pex group plhigh rank 100 playerladder" >/dev/null
        rcon "pex group plhigh add permissions.manage.groups.list" >/dev/null
        rcon "pex user PexBot group add pllow" >/dev/null
        denied "denied on the bottom of a ladder"
        rcon "pex promote PexBot playerladder" >/dev/null
        allowed "allowed after a promotion"
        rcon "pex demote PexBot playerladder" >/dev/null
        denied "denied after a demotion"
        rcon "pex user PexBot group remove pllow" >/dev/null

        player 'hello from PexBot' >/dev/null
        if log | grep 'hello from PexBot' >/dev/null; then
            echo "ok   player: chat message delivered"
        else
            fail "player: chat message was not broadcast"
        fi

        if [ "${SKIP_SLOW:-0}" != 1 ]; then
            # The player stays online: each expiry must reach the server without a rejoin.
            rcon "pex group playergroup create" >/dev/null
            rcon "pex group playergroup add permissions.manage.groups.list" >/dev/null
            rcon "pex group playergroup add minecraft.command.gamemode" >/dev/null
            rcon "pex group playergroup add bukkit.command.gamemode" >/dev/null
            player_start=$(date +%s)
            rcon "pex user PexBot group add playergroup * 40" >/dev/null
            allowed "allowed in a timed group"
            check_player "allowed /gamemode in a timed group" "/gamemode creative" "$gm_changed" "$gm_denied"
            wait_until $((player_start + 45))
            denied "denied after the timed group expired"
            check_player "denied /gamemode after the timed group expired" "/gamemode survival" "$gm_denied" "$gm_changed"

            player_start=$(date +%s)
            rcon "pex user PexBot timed add permissions.manage.groups.list 30" >/dev/null
            allowed "allowed with a timed permission"
            wait_until $((player_start + 35))
            denied "denied after the timed permission expired"
        fi
    fi
fi

if [ "${SKIP_SLOW:-0}" != 1 ]; then
    # timedb, the user's second timed group, expires on its own schedule as well.
    section "timed expiry of a later group"
    wait_until $((timed_start + 185))
    expect_not "pex user Carol check timedb.node" "$(has timedb.node)"
    expect_not "pex user Carol group list" 'timedb'

    section "restart"
    expect "pex user Dave group add timeda * 20" 'added'
    offline_start=$(date +%s)
    expect "pex user Dave group add smoke" 'added'
    starts="$(log | grep -cE "$ready" || true)"
    docker stop -t 60 "$name" >/dev/null
    wait_until $((offline_start + 25))
    docker start "$name" >/dev/null
    wait_for_start "$starts"
    wait_for_rcon
    # Expired while the server was down.
    expect_not "pex user Dave group list" 'timeda'
    # Everything else survived.
    expect "pex user Dave group list" 'smoke'
    expect "pex user Dave check smoke.node" "$(has smoke.node)"
    expect "pex user Bob group list" 'rank2'
    expect "pex user Erin group list" 'smokeother'
    expect "pex user Hana check wild.anything" 'Player "[^"]*" has "wild\.\*"'
    expect "pex user Carol group list" 'timedlong'
    expect "pex user Carol check carol.long" "$(has carol.long)"
    expect "pex user Alice get smoke-option" 'option "smoke-option" = "7"'
    expect "pex world world_the_end" 'inherits'
    expect "pex group rank2 rank" "rank2 rank is 200"
fi

echo "--- server log ---"
# Bukkit refuses PEX's synchronous events off the main thread; before the fix this
# silently stopped timed groups from expiring.
if log | grep -E 'may only be triggered synchronously' >/dev/null; then
    log | grep -B2 -A10 'may only be triggered synchronously' | head -30
    fail "an event was fired off the main thread"
fi
if log | grep -E 'Failed to expire timed groups' >/dev/null; then
    log | grep -A15 'Failed to expire timed groups' | head -30
    fail "timed group expiry raised an error"
fi
if log | grep -E '^\s+at ru\.tehkode\.' >/dev/null; then
    log | grep -B8 -A12 -E '^\s+at ru\.tehkode\.' | head -80
    fail "stack trace from PermissionsEx in the server log"
fi
if log | grep -E 'bStats metrics are unavailable' >/dev/null; then
    fail "bStats did not start"
fi
[ "$failures" = 0 ] && echo "ok   no PermissionsEx errors in the server log"

if [ "$failures" -gt 0 ]; then
    plugin_log
    echo "FAILED: $failures check(s) on $type $version ($java)"
    exit 1
fi

echo "PASSED: $type $version ($java)"
