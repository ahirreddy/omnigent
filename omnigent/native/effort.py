"""Reasoning effort observed by a specific live terminal."""

from __future__ import annotations

from typing import Annotated

from pydantic import (
    BaseModel,
    ConfigDict,
    Field,
    SerializerFunctionWrapHandler,
    StringConstraints,
    model_serializer,
)

from omnigent.native.goals import GoalSource

EFFORT_REPORT = "external_native_reasoning_effort"


class NativeEffort(BaseModel):
    """An explicit null value is the harness default."""

    model_config = ConfigDict(strict=True, extra="forbid")
    value: (
        Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=64)]
        | None
    )

    @model_serializer(mode="wrap")
    def serialize_value(self, handler: SerializerFunctionWrapHandler):
        """Keep the confirmed default in responses serialized with exclude_none."""
        data = handler(self)
        data["value"] = self.value
        return data


class NativeEffortReport(NativeEffort):
    """Scope an ordered observation to the bound runner and native session."""

    source: GoalSource
    external_session_id: Annotated[str, StringConstraints(min_length=1, max_length=128)]
    runner_id: str | None
    reported_at: Annotated[int, Field(gt=0, le=2**53 - 1)]
