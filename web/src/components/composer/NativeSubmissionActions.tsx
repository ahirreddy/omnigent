import { useEffect, useState } from "react";
import { Button } from "@/components/ui/button";
import type { NativeSubmissionMode } from "@/lib/messageQueue";
import { getNativeSubmissionModes } from "@/lib/sessionsApi";

export function useNativeSubmissionModes(sessionId: string | null) {
  const [revision, setRevision] = useState(0);
  const [answer, setAnswer] = useState<{
    sessionId: string;
    modes: NativeSubmissionMode[] | null;
  } | null>(null);
  const refresh = () => setRevision((current) => current + 1);
  useEffect(() => {
    if (sessionId === null) {
      setAnswer(null);
      return;
    }
    const controller = new AbortController();
    let timer: number | undefined;
    const publish = (modes: NativeSubmissionMode[] | null) => {
      if (controller.signal.aborted) return;
      setAnswer({ sessionId, modes });
      // Some harnesses expose steering only after their turn has started.
      if (document.visibilityState !== "hidden") timer = window.setTimeout(refresh, 5000);
    };
    void getNativeSubmissionModes(sessionId, controller.signal).then(publish, () => publish(null));
    window.addEventListener("online", refresh);
    window.addEventListener("focus", refresh);
    return () => {
      window.clearTimeout(timer);
      controller.abort();
      window.removeEventListener("online", refresh);
      window.removeEventListener("focus", refresh);
    };
  }, [sessionId, revision]);
  const modes = answer?.sessionId === sessionId ? answer?.modes : undefined;
  const notice =
    modes === undefined
      ? "Checking how the harness can receive this message…"
      : modes === null
        ? "Couldn’t check the harness’s submission options."
        : modes.length === 0
          ? "This harness can’t receive follow-ups while it’s working."
          : null;
  return { modes, notice, refresh };
}

export function NativeSubmissionActions({
  submission,
  disabled,
  retryMode,
  onSend,
}: {
  submission: ReturnType<typeof useNativeSubmissionModes>;
  disabled: boolean;
  retryMode?: NativeSubmissionMode;
  onSend: (mode: NativeSubmissionMode) => void;
}) {
  if (retryMode)
    return (
      <Button
        type="button"
        size="sm"
        variant="outline"
        disabled={disabled}
        onClick={() => onSend(retryMode)}
      >
        {retryMode === "queue" ? "Retry Queue" : "Retry Send now"}
      </Button>
    );
  return (
    <div className="flex min-w-0 flex-wrap items-center justify-end gap-1">
      {submission.notice && (
        <span role="status" className="text-xs text-muted-foreground">
          {submission.notice}
        </span>
      )}
      {submission.notice && submission.modes !== undefined && (
        <Button type="button" variant="ghost" size="sm" onClick={submission.refresh}>
          Check again
        </Button>
      )}
      {(["queue", "steer"] as const).map((mode) => (
        <Button
          key={mode}
          type="button"
          size="sm"
          variant="outline"
          disabled={disabled || !submission.modes?.includes(mode)}
          onClick={() => onSend(mode)}
        >
          {mode === "queue" ? "Queue" : "Send now"}
        </Button>
      ))}
    </div>
  );
}
