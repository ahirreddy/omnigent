"""Translate Codex thread goal objects for API responses and harness observations."""


def codex_goal_to_api(goal: dict[str, object]) -> dict[str, object]:
    """
    Convert a Codex app-server goal object to Omnigent API field names.

    Codex app-server speaks camelCase JSON-RPC fields. The AP/UI session
    API uses snake_case, so normalize the goal at the runner boundary
    before returning it through ``/events``.
    """

    def required_str(name: str) -> str:
        value = goal.get(name)
        if not isinstance(value, str):
            raise ValueError(f"malformed upstream goal: missing string {name!r}")
        return value

    def required_non_negative_int(name: str) -> int:
        value = goal.get(name)
        if isinstance(value, bool) or not isinstance(value, int) or value < 0:
            raise ValueError(f"malformed upstream goal: missing non-negative integer {name!r}")
        return value

    def optional_int(name: str) -> int | None:
        value = goal.get(name)
        if value is None:
            return None
        if isinstance(value, bool) or not isinstance(value, int):
            raise ValueError(f"malformed upstream goal: invalid integer {name!r}")
        return value

    token_budget = goal.get("tokenBudget")
    if token_budget is not None and (
        isinstance(token_budget, bool) or not isinstance(token_budget, int) or token_budget <= 0
    ):
        raise ValueError("malformed upstream goal: invalid integer 'tokenBudget'")

    return {
        "thread_id": required_str("threadId"),
        "objective": required_str("objective"),
        "status": required_str("status"),
        "token_budget": token_budget,
        "tokens_used": required_non_negative_int("tokensUsed"),
        "time_used_seconds": required_non_negative_int("timeUsedSeconds"),
        "created_at": optional_int("createdAt"),
        "updated_at": optional_int("updatedAt"),
    }
