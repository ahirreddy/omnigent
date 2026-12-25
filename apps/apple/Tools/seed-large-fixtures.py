#!/usr/bin/env python3
"""Seed a large data set for profiling the native apps."""

import argparse
import dataclasses
import hashlib
import json
import os
import time
import urllib.request
from dataclasses import dataclass
from pathlib import Path

PROJECT_NAMES = ["Atlas API", "Billing", "Mobile shell", "Data pipeline", "Docs site", "Infra"]
TOPICS = [
    "flaky login test",
    "cache invalidation",
    "rate limiter",
    "migration rollback",
    "search ranking",
    "upload retries",
    "dark mode colors",
    "release notes",
    "memory leak",
    "websocket reconnect",
    "CSV export",
    "permissions audit",
]
VERBS = ["Fix", "Investigate", "Refactor", "Review", "Document", "Speed up", "Add tests for"]
TOOLS = ["bash", "read_file", "apply_patch", "grep"]
DAY = 86_400


@dataclass(frozen=True)
class SessionPlan:
    session_id: str
    title: str
    project: int | None
    age_seconds: int
    turns: int
    long: bool
    pinned: bool = False
    archived: bool = False
    family: str | None = None
    owner: str = "local"


@dataclass(frozen=True)
class ItemSpec:
    type: str
    response_id: str
    data: dict
    stable_id: str


def fixed_id(*parts: object) -> str:
    return hashlib.sha256("/".join(map(str, parts)).encode()).hexdigest()[:32]


def plan_sessions(count: int, long_count: int, long_turns: int) -> list[SessionPlan]:
    plans = [
        SessionPlan(
            fixed_id("perf-long", i),
            f"Perf long transcript {i + 1}",
            i % len(PROJECT_NAMES),
            60 * (i + 1),
            long_turns + 150 * i,
            True,
        )
        for i in range(long_count)
    ]
    plans.extend(
        SessionPlan(
            fixed_id("perf-session", i),
            f"{VERBS[(i // len(TOPICS)) % len(VERBS)]} {TOPICS[i % len(TOPICS)]} #{i + 1}",
            None if i % 5 == 4 else i % len(PROJECT_NAMES),
            600 + (i * 60 * DAY) // max(count, 1),
            1 + i % 4,
            False,
        )
        for i in range(count)
    )
    return plans


def plan_sidebar(
    plans: list[SessionPlan], pinned: int, archived: int, families: int, shared: int
) -> list[SessionPlan]:
    short = [i for i, p in enumerate(plans) if not p.long]
    result = list(plans)

    def spread(candidates: list[int], count: int, offset: int) -> list[int]:
        if count <= 0 or not candidates:
            return []
        step = max(1, len(candidates) // count)
        return candidates[offset % step :: step][:count]

    for i in spread(short, archived, 1):
        result[i] = dataclasses.replace(result[i], archived=True)
    active = [i for i in short if not result[i].archived]
    for i in spread(active, pinned, 2):
        result[i] = dataclasses.replace(result[i], pinned=True)
    free = [i for i in active if not result[i].pinned]
    for group in spread(free[::3], families, 0):
        members = [i for i in free if group <= i][:3]
        family = result[members[0]].session_id
        for i in members:
            result[i] = dataclasses.replace(result[i], family=family)
    result.extend(
        SessionPlan(
            fixed_id("perf-shared", i),
            f"Shared: {TOPICS[i % len(TOPICS)]} #{i + 1}",
            None,
            900 + (i * 30 * DAY) // max(shared, 1),
            1,
            False,
            owner="teammate",
        )
        for i in range(shared)
    )
    return result


def code_block(turn: int, lines: int) -> str:
    body = [
        f"// Generated for turn {turn}",
        f"struct Model{turn}: Codable, Hashable {{",
        *(
            f'  var field{n}: [String: Int] = ["key{n}": {turn * n % 997}]'
            for n in range(lines - 4)
        ),
        "}",
        f"let models = (0..<{turn + 3}).map {{ _ in Model{turn}() }}",
    ]
    return "```swift\n" + "\n".join(body) + "\n```"


def table(turn: int, rows: int) -> str:
    statuses = ["done", "in progress", "blocked"]
    out = [
        "| Step | Owner | Status | Latency (ms) | Notes |",
        "| --- | :---: | --- | ---: | --- |",
    ]
    out.extend(
        f"| {r + 1} | team-{r % 4} | {statuses[(turn + r) % 3]} | {(turn * 37 + r * 11) % 900} "
        f"| `item_{turn}_{r}` with **bold** text |"
        for r in range(rows)
    )
    return "\n".join(out)


def assistant_text(turn: int) -> str:
    topic = TOPICS[turn % len(TOPICS)]
    parts = [
        f"## Step {turn}: {topic}",
        f"I looked at the {topic} path again. The handler calls `process(batch:)` once per "
        "item, which is quadratic for large batches; batching the writes fixes it. See "
        "[the design note](https://example.com/design) for the background.",
        "- Moved the parsing out of the hot loop\n- Kept the public API unchanged\n"
        "  - nested detail with *emphasis*\n- Added a regression test",
    ]
    if turn % 2 == 0:
        parts.append(code_block(turn, 40 + turn % 60))
    if turn % 3 == 0:
        parts.append(table(turn, 8))
    if turn % 4 == 0:
        parts.append("- [x] reproduce\n- [x] fix\n- [ ] ship the release")
    if turn % 5 == 0:
        parts.append(
            f"The cost is \\(O(n \\log n)\\) for \\(n = {turn}\\) items:\n\n"
            "$$\nT(n) = 2T\\left(\\frac{n}{2}\\right) + \\Theta(n)\n$$"
        )
    if turn % 7 == 0:
        parts.append(
            "```mermaid\ngraph TD\n  A[Request] --> B{Cached?}\n  B -->|Yes| C[Serve]\n"
            "  B -->|No| D[Fetch] --> C\n```"
        )
    parts.append("> Note: this is seeded profiling data, not a real answer.")
    return "\n\n".join(parts)


def tool_output(name: str, turn: int, call: int) -> str:
    if name == "apply_patch":
        lines = [
            f"diff --git a/Sources/File{turn}.swift b/Sources/File{turn}.swift",
            f"--- a/Sources/File{turn}.swift",
            f"+++ b/Sources/File{turn}.swift",
            "@@ -1,8 +1,8 @@",
        ]
        for line in range(8):
            lines += [f"-  let old{line} = {line}", f"+  let new{line} = {line * 2}"]
        return "\n".join(lines)
    return "\n".join(f"{name} line {n}: turn {turn} call {call} ok" for n in range(20 + turn % 40))


def _msg_item(
    session_id: str, turn: int, role: str, response_id: str, text: str, agent: str | None = None
) -> ItemSpec:
    data: dict = {
        "role": role,
        "content": [{"type": "input_text" if role == "user" else "output_text", "text": text}],
    }
    if agent is not None:
        data["agent"] = agent
    return ItemSpec("message", response_id, data, fixed_id(session_id, turn, role))


def turn_items(session_id: str, turn: int, agent: str) -> list[ItemSpec]:
    response = f"resp_{fixed_id(session_id, 'resp', turn)}"
    items = [
        _msg_item(
            session_id,
            turn,
            "user",
            f"turn_{fixed_id(session_id, 'user', turn)}",
            user_prompt(turn),
        )
    ]
    if turn % 3 == 0:
        items.append(
            ItemSpec(
                "reasoning",
                response,
                {
                    "agent": agent,
                    "summary": [
                        {
                            "type": "summary_text",
                            "text": f"Checking how the {TOPICS[turn % 12]} code is called.",
                        }
                    ],
                },
                fixed_id(session_id, turn, "reasoning"),
            )
        )
    for call in range(turn % 4):
        name = TOOLS[(turn + call) % len(TOOLS)]
        call_id = f"call_{fixed_id(session_id, turn, call)[:24]}"
        args = json.dumps({"path": f"Sources/File{turn}.swift", "command": f"{name} {turn}"})
        items.extend(
            [
                ItemSpec(
                    "function_call",
                    response,
                    {"agent": agent, "name": name, "arguments": args, "call_id": call_id},
                    fixed_id(session_id, turn, call, "call"),
                ),
                ItemSpec(
                    "function_call_output",
                    response,
                    {"call_id": call_id, "output": tool_output(name, turn, call)},
                    fixed_id(session_id, turn, call, "output"),
                ),
            ]
        )
    items.append(_msg_item(session_id, turn, "assistant", response, assistant_text(turn), agent))
    return items


def short_turn_items(session_id: str, turn: int, agent: str) -> list[ItemSpec]:
    return [
        _msg_item(
            session_id,
            turn,
            "user",
            f"turn_{fixed_id(session_id, 'user', turn)}",
            user_prompt(turn),
        ),
        _msg_item(
            session_id,
            turn,
            "assistant",
            f"resp_{fixed_id(session_id, 'resp', turn)}",
            f"Done: step {turn} is **fixed**.",
            agent,
        ),
    ]


def user_prompt(turn: int) -> str:
    text = f"Next: look at the {TOPICS[turn % len(TOPICS)]} problem (step {turn})."
    if turn % 11 == 0:
        trace = "\n".join(f"  at frame{d} (File{d}.swift:{d * 7})" for d in range(12))
        text += f"\n\n```\nFatal error: index out of range\n{trace}\n```"
    return text


def request_json(server: str, method: str, path: str, body: dict | None = None) -> dict:
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(
        server + path, data=data, method=method, headers={"Content-Type": "application/json"}
    )
    with urllib.request.urlopen(req, timeout=30) as response:
        return json.load(response)


def ensure_projects(server: str) -> list[str]:
    existing = {p["name"]: p["id"] for p in request_json(server, "GET", "/v1/projects")["data"]}
    for name in PROJECT_NAMES:
        if name not in existing:
            existing[name] = request_json(server, "POST", "/v1/projects", {"name": name})["id"]
    return [existing[name] for name in PROJECT_NAMES]


def mock_agent(server: str) -> dict:
    for agent in request_json(server, "GET", "/v1/agents?scope=user")["data"]:
        if agent["name"] == "mock-model":
            return agent
    raise SystemExit("Install the mock-model agent first (just apple-mock-agent).")


def online_host(server: str) -> str:
    online = [
        h["host_id"]
        for h in request_json(server, "GET", "/v1/hosts")["hosts"]
        if h.get("status") == "online"
    ]
    if not online:
        raise SystemExit("No online host: start the local services (just apple-services start).")
    return online[0]


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    repo = Path(__file__).resolve().parents[3]
    parser.add_argument(
        "--runtime",
        type=Path,
        default=repo / ".native-lab-server",
        help="local server runtime directory",
    )
    parser.add_argument("--server", default="http://127.0.0.1:6767")
    parser.add_argument("--sessions", type=int, default=320)
    parser.add_argument("--long", type=int, default=3, help="how many long transcripts")
    parser.add_argument("--long-turns", type=int, default=500, help="turns in the first long one")
    parser.add_argument("--pinned", type=int, default=0, help="short sessions to pin")
    parser.add_argument("--archived", type=int, default=0, help="short sessions to archive")
    parser.add_argument("--families", type=int, default=0, help="families of three siblings")
    parser.add_argument("--shared", type=int, default=0, help="sessions a teammate shares")
    seed(parser.parse_args())


def seed(args: argparse.Namespace) -> None:
    runtime = args.runtime.resolve()
    database = runtime / "data" / "chat.db"
    if not database.is_file() or database.is_symlink():
        raise SystemExit("Start the local server first; the fixture DB must not be a symlink.")
    os.environ["OMNIGENT_CONFIG_HOME"] = str(runtime / "config")
    os.environ["OMNIGENT_DATA_DIR"] = str(runtime / "data")
    os.environ["DO_NOT_TRACK"] = "1"

    from sqlalchemy import update

    from omnigent.db.db_models import SqlConversation, SqlConversationMetadata
    from omnigent.db.utils import get_or_create_engine
    from omnigent.entities import (
        FunctionCallData,
        FunctionCallOutputData,
        MessageData,
        NewConversationItem,
        ReasoningData,
    )
    from omnigent.stores.conversation_store import pinned_label_key
    from omnigent.stores.conversation_store.sqlalchemy_store import SqlAlchemyConversationStore
    from omnigent.stores.permission_store.sqlalchemy_store import SqlAlchemyPermissionStore

    models = {
        "message": MessageData,
        "reasoning": ReasoningData,
        "function_call": FunctionCallData,
        "function_call_output": FunctionCallOutputData,
    }
    uri = f"sqlite:///{database}"
    agent, projects = mock_agent(args.server), ensure_projects(args.server)
    host_id = online_host(args.server) if args.long else None
    conversations, permissions = SqlAlchemyConversationStore(uri), SqlAlchemyPermissionStore(uri)
    permissions.ensure_user("local")
    if args.shared:
        permissions.ensure_user("teammate")
    engine, now, created = get_or_create_engine(uri), int(time.time()), 0
    plans = plan_sidebar(
        plan_sessions(args.sessions, args.long, args.long_turns),
        args.pinned,
        args.archived,
        args.families,
        args.shared,
    )
    for plan in plans:
        existing = conversations.get_conversation(plan.session_id)
        if existing is not None:
            if existing.title != plan.title:
                raise SystemExit(f"Refusing to modify an unexpected session: {plan.session_id}")
            continue
        conversations.create_conversation(
            conversation_id=plan.session_id,
            title=plan.title,
            agent_id=agent["id"],
            host_id=host_id if plan.long else None,
            workspace=str(runtime / "chat-workspace") if plan.long else None,
            project_id=None if plan.project is None else projects[plan.project],
        )
        build, batch = turn_items if plan.long else short_turn_items, []
        for turn in range(1, plan.turns + 1):
            batch.extend(
                NewConversationItem(
                    type=s.type,
                    response_id=s.response_id,
                    data=models[s.type](**s.data),
                    stable_id=s.stable_id,
                )
                for s in build(plan.session_id, turn, agent["name"])
            )
            if len(batch) >= 400:
                conversations.append(plan.session_id, batch)
                batch = []
        if batch:
            conversations.append(plan.session_id, batch)
        stamp = now - plan.age_seconds
        if plan.pinned:
            conversations.set_labels(
                plan.session_id, {pinned_label_key("local"): str(stamp * 1000)}
            )
        with engine.begin() as conn:
            conn.execute(
                update(SqlConversation)
                .where(SqlConversation.workspace_id == 0, SqlConversation.id == plan.session_id)
                .values(created_at=stamp, updated_at=stamp, archived=plan.archived)
            )
            if plan.family is not None:
                conn.execute(
                    update(SqlConversationMetadata)
                    .where(
                        SqlConversationMetadata.workspace_id == 0,
                        SqlConversationMetadata.id == plan.session_id,
                    )
                    .values(family_id=plan.family)
                )
        permissions.grant(plan.owner, plan.session_id, 4)
        if plan.owner != "local":
            permissions.grant("local", plan.session_id, 1)
        created += 1
    print(
        f"Seeded {created} new sessions ({args.sessions} short, {args.long} long, "
        f"{args.shared} shared planned) in {len(projects)} projects. "
        "No host, runner or model was started."
    )


if __name__ == "__main__":
    main()
