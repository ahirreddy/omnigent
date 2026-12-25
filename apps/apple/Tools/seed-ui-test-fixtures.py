#!/usr/bin/env python3
"""Seed UI test fixture sessions (conversation, paged history, tasks) and workspace."""

import argparse
import hashlib
import importlib.util
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

TITLE, PAGED_TITLE, TASKS_TITLE = "UI test fixture", "UI test paged history", "UI test tasks"
TASK_TODOS = [
    {
        "id": "task-read",
        "content": "Read the workspace",
        "status": "completed",
        "activeForm": "Reading the workspace",
    },
    {
        "id": "task-fix",
        "content": "Fix the greeting",
        "status": "in_progress",
        "activeForm": "Fixing the greeting",
    },
    {
        "id": "task-test",
        "content": "Write a test",
        "status": "pending",
        "activeForm": "Writing a test",
    },
]
DEMO_CHAPTERS = (
    "WEBVTT\n\n00:00.000 --> 00:01.000\nSay hello\n\n00:01.000 --> 00:02.000\nSay goodbye\n"
)
PAGED_TURNS = 60
WORKSPACE_FILES = {
    "README.md": "# UI test fixture\n\nA workspace the native UI tests browse and edit.\n",
    "docs/guide.md": "# Guide\n\nSteps the tests read.\n",
    "src/main.swift": 'print("Hello from the UI test fixture")\n',
    "src/model/user.swift": "struct User {\n  let name: String\n}\n",
    "notes.md": "# Notes\n\nOpened in Quick Look and shared by the browser tests.\n",
}
NOTES_PDF = (
    b"%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n"
    b"2 0 obj<</Type/Pages/Kids[3 0 R]/Count 1>>endobj\n"
    b"3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 200 200]>>endobj\n"
    b"trailer<</Root 1 0 R>>\n%%EOF\n"
)


def load_large_seeder():
    path = Path(__file__).with_name("seed-large-fixtures.py")
    spec = importlib.util.spec_from_file_location("seed_large_fixtures", path)
    if spec is None or spec.loader is None:
        raise SystemExit(f"Cannot load {path}")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def write_workspace(root: Path) -> None:
    if root.is_symlink():
        raise SystemExit(f"Refusing a symlinked workspace: {root}")
    if root.exists():
        shutil.rmtree(root)
    for rel, text in WORKSPACE_FILES.items():
        path = root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
    (root / "notes.pdf").write_bytes(NOTES_PDF)
    write_demo_video(root / "media")


def write_demo_video(folder: Path) -> None:
    folder.mkdir(parents=True, exist_ok=True)
    (folder / "demo.mp4.chapters.vtt").write_text(DEMO_CHAPTERS)
    cmd = [
        "say",
        "-o",
        str(folder / "demo.mp4"),
        "--file-format=mp4f",
        "--data-format=aac",
        "Hello. Goodbye.",
    ]
    try:
        subprocess.run(cmd, check=True, capture_output=True, timeout=60)
    except (OSError, subprocess.SubprocessError) as error:
        print(f"Could not record media/demo.mp4: {error}", file=sys.stderr)


def items(session_id: str, agent: str, fixed_id) -> list[tuple[str, str, dict, str]]:
    response = f"resp_{fixed_id(session_id, 'resp')}"
    call_id = f"call_{fixed_id(session_id, 'call')[:24]}"
    answer = (
        "The workspace has a **README**, a `docs` folder and Swift sources under `src`. "
        "See [Example Domain](https://example.com) for the format."
    )
    return [
        (
            "message",
            f"turn_{fixed_id(session_id, 'user')}",
            {
                "role": "user",
                "content": [
                    {"type": "input_text", "text": "List the workspace and summarize it."}
                ],
            },
            fixed_id(session_id, "user"),
        ),
        (
            "function_call",
            response,
            {
                "agent": agent,
                "name": "bash",
                "arguments": json.dumps({"command": "ls -R"}),
                "call_id": call_id,
            },
            fixed_id(session_id, "call"),
        ),
        (
            "function_call_output",
            response,
            {"call_id": call_id, "output": "README.md\ndocs\nsrc\n\n./docs:\nguide.md"},
            fixed_id(session_id, "output"),
        ),
        (
            "message",
            response,
            {
                "role": "assistant",
                "agent": agent,
                "content": [{"type": "output_text", "text": answer}],
            },
            fixed_id(session_id, "assistant"),
        ),
    ]


def _seed_once(
    conversations, permissions, session_id: str, title: str, agent_id: str, new_items, todos=None
) -> None:
    existing = conversations.get_conversation(session_id)
    if existing is not None:
        if existing.title != title:
            raise SystemExit(f"Refusing to modify an unexpected session: {session_id}")
        return
    conversations.create_conversation(conversation_id=session_id, title=title, agent_id=agent_id)
    conversations.append(session_id, new_items)
    if todos is not None:
        conversations.set_session_todos(session_id, todos)
    permissions.grant("local", session_id, 4)


def seed_paged(large, conversations, permissions, agent: dict) -> None:
    from omnigent.entities import MessageData, NewConversationItem

    session_id = large.fixed_id("ui-test", "paged")
    new_items = [
        NewConversationItem(
            type=s.type,
            response_id=s.response_id,
            data=MessageData(**s.data),
            stable_id=s.stable_id,
        )
        for turn in range(1, PAGED_TURNS + 1)
        for s in large.short_turn_items(session_id, turn, agent["name"])
    ]
    _seed_once(conversations, permissions, session_id, PAGED_TITLE, agent["id"], new_items)


def seed_tasks(large, conversations, permissions, agent: dict) -> None:
    from omnigent.entities import MessageData, NewConversationItem, ResourceEventData

    session_id = large.fixed_id("ui-test", "tasks")
    new_items = [
        NewConversationItem(
            type="message",
            response_id=f"turn_{large.fixed_id(session_id, 'user')}",
            data=MessageData(
                role="user",
                content=[{"type": "input_text", "text": "Fix the greeting and test it."}],
            ),
            stable_id=large.fixed_id(session_id, "user"),
        )
    ]
    for todo, status in ((TASK_TODOS[0], "done"), (TASK_TODOS[1], "started")):
        stable = hashlib.sha256(
            f"{session_id}:todo:{todo['id']}:{status}:seed".encode()
        ).hexdigest()[:32]
        new_items.append(
            NewConversationItem(
                type="resource_event",
                response_id=f"journal_{stable}",
                stable_id=stable,
                data=ResourceEventData(
                    event_type="session.journal.task",
                    resource_id=todo["id"],
                    resource_type="journal",
                    resource={
                        "name": todo["content"],
                        "status": status,
                        "text": None,
                        "entry_id": None,
                        "native": True,
                    },
                ),
            )
        )
    _seed_once(
        conversations, permissions, session_id, TASKS_TITLE, agent["id"], new_items, TASK_TODOS
    )


def has_grown(large, server: str, session_id: str, seeded: int) -> bool:
    return (
        len(
            large.request_json(
                server, "GET", f"/v1/sessions/{session_id}/items?limit={seeded + 1}"
            )["data"]
        )
        > seeded
    )


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    repo = Path(__file__).resolve().parents[3]
    parser.add_argument(
        "--runtime",
        type=Path,
        default=Path(os.environ.get("OMNIGENT_LAB_RUNTIME", repo / ".native-lab-server")),
        help="local server runtime directory",
    )
    parser.add_argument("--server", default="http://127.0.0.1:6767")
    seed(parser.parse_args())


def seed(args: argparse.Namespace) -> None:
    runtime = args.runtime.resolve()
    database = runtime / "data" / "chat.db"
    if not database.is_file() or database.is_symlink():
        raise SystemExit(f"No local server database at {database}; pass --runtime.")
    os.environ["OMNIGENT_CONFIG_HOME"] = str(runtime / "config")
    os.environ["OMNIGENT_DATA_DIR"] = str(runtime / "data")
    os.environ["DO_NOT_TRACK"] = "1"

    from omnigent.entities import (
        FunctionCallData,
        FunctionCallOutputData,
        MessageData,
        NewConversationItem,
    )
    from omnigent.stores.conversation_store.sqlalchemy_store import SqlAlchemyConversationStore
    from omnigent.stores.permission_store.sqlalchemy_store import SqlAlchemyPermissionStore

    large, workspace = load_large_seeder(), runtime / "ui-test-workspace"
    write_workspace(workspace)
    session_id, uri = large.fixed_id("ui-test", "conversation"), f"sqlite:///{database}"
    conversations, permissions = SqlAlchemyConversationStore(uri), SqlAlchemyPermissionStore(uri)
    agent = large.mock_agent(args.server)
    seed_paged(large, conversations, permissions, agent)
    seed_tasks(large, conversations, permissions, agent)
    existing = conversations.get_conversation(session_id)
    if existing is not None:
        if existing.title != TITLE:
            raise SystemExit(f"Refusing to modify an unexpected session: {session_id}")
        seeded = len(items(session_id, agent["name"], large.fixed_id))
        if not has_grown(large, args.server, session_id, seeded):
            if existing.runner_id is None and existing.host_id is not None:
                launch_runner(large, args.server, existing.host_id, session_id, workspace)
            print(session_id, workspace)
            return
        large.request_json(args.server, "DELETE", f"/v1/sessions/{session_id}")
        write_workspace(workspace)
    host_id = large.online_host(args.server)
    conversations.create_conversation(
        conversation_id=session_id,
        title=TITLE,
        agent_id=agent["id"],
        host_id=host_id,
        workspace=str(workspace),
    )
    models = {
        "message": MessageData,
        "function_call": FunctionCallData,
        "function_call_output": FunctionCallOutputData,
    }
    conversations.append(
        session_id,
        [
            NewConversationItem(type=k, response_id=r, data=models[k](**d), stable_id=s)
            for k, r, d, s in items(session_id, agent["name"], large.fixed_id)
        ],
    )
    permissions.grant("local", session_id, 4)
    launch_runner(large, args.server, host_id, session_id, workspace)
    print(session_id, workspace)


def launch_runner(large, server: str, host_id: str, session_id: str, workspace: Path) -> None:
    large.request_json(
        server,
        "POST",
        f"/v1/hosts/{host_id}/runners",
        {"session_id": session_id, "workspace": str(workspace)},
    )


if __name__ == "__main__":
    main()
