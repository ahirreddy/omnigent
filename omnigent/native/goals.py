"""Snapshots of confirmed goals from the session's native harness."""

from __future__ import annotations

from typing import Annotated, Literal

from pydantic import (
    BaseModel,
    ConfigDict,
    Field,
    SerializerFunctionWrapHandler,
    StringConstraints,
    model_serializer,
)

GOAL_REPORT = "external_native_goal"
GoalSource = Literal["claude-native", "codex-native"]


class NativeGoal(BaseModel):
    """The objective and lifecycle status reported by the harness."""

    model_config = ConfigDict(strict=True, extra="forbid")
    objective: Annotated[
        str, StringConstraints(strip_whitespace=True, min_length=1, max_length=4000)
    ]
    status: Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=64)]
    thread_id: str | None = None
    token_budget: Annotated[int, Field(gt=0)] | None = None
    tokens_used: Annotated[int, Field(ge=0)] | None = None
    time_used_seconds: Annotated[int, Field(ge=0)] | None = None
    created_at: int | None = None
    updated_at: int | None = None


class NativeGoalSnapshot(BaseModel):
    """One ordered observation. A null goal records a confirmed clear."""

    model_config = ConfigDict(strict=True, extra="forbid")
    source: GoalSource
    reported_at: Annotated[int, Field(gt=0, le=2**53 - 1)]
    goal: NativeGoal | None

    @model_serializer(mode="wrap")
    def serialize_snapshot(self, handler: SerializerFunctionWrapHandler) -> dict[str, object]:
        """Keep an explicit clear even in session lists serialized with exclude_none."""
        data = handler(self)
        if self.goal is None:
            data["goal"] = None
        return data


class NativeGoalReport(NativeGoalSnapshot):
    """Bind even a clear to the reporting process and its specific native thread."""

    external_session_id: Annotated[str, StringConstraints(min_length=1, max_length=128)]
    runner_id: str | None

    def snapshot(self) -> NativeGoalSnapshot:
        return NativeGoalSnapshot(source=self.source, reported_at=self.reported_at, goal=self.goal)


class StoredNativeGoal(BaseModel):
    """Keep the reporter's clock separate from the revision clients compare across runners."""

    report: NativeGoalReport
    published_at: int

    def public_snapshot(self) -> NativeGoalSnapshot:
        snapshot = self.report.snapshot()
        snapshot.reported_at = self.published_at
        return snapshot
