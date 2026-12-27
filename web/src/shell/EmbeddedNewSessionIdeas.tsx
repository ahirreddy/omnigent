// Standalone Agent Factory starter ideas host for the native Apple New Session page.
// Renders only the below-composer "Build your Agent Factory" marquee and categorized idea cards,
// gated on the server's `factory` + `factory_home_ideas` flags, and bridges height + card clicks
// back to the native Swift composer.

import { useCallback, useEffect, useLayoutEffect, useRef, useState } from "react";
import { RenderErrorBoundary } from "@/components/RenderErrorBoundary";
import { isFeatureEnabled } from "@/lib/capabilities";
import { useServerInfo } from "@/lib/CapabilitiesContext";
import FactoryHomeIdeas from "@/shell/newSessionHome/FactoryHomeIdeas";
import type { HomeIdea } from "@/shell/newSessionHome/homeIdeas";
import type { HomeProjectIdea } from "@/shell/newSessionHome/useHomeProject";
import "@/shell/newSessionHome/newSessionHome.css";

interface NativeHostMessage {
  type: string;
  [key: string]: unknown;
}

function postNativeHost(message: NativeHostMessage): void {
  try {
    const webkit = (
      window as unknown as {
        webkit?: { messageHandlers?: { omnigentHost?: { postMessage: (msg: unknown) => void } } };
      }
    ).webkit;
    webkit?.messageHandlers?.omnigentHost?.postMessage(message);
  } catch {
    // Ignore when previewed outside the native WKWebView host.
  }
}

const EMBED_STYLE = `
  html, body, #root {
    background: transparent !important;
    overflow: hidden !important;
    margin: 0 !important;
    padding: 0 !important;
    min-height: 0 !important;
    height: auto !important;
  }
  .embedded-new-session-ideas {
    display: flow-root;
    width: 100%;
    padding-top: 128px;
    background: transparent !important;
  }
  .embedded-new-session-ideas .home-factory {
    margin-top: 0;
  }
  @media (width < 680px) {
    .embedded-new-session-ideas {
      padding-top: 72px;
    }
  }
`;

export function EmbeddedNewSessionIdeas() {
  const info = useServerInfo();
  const containerRef = useRef<HTMLDivElement | null>(null);
  const lastReportedRef = useRef<{ height: number; available: boolean } | null>(null);
  const [chosenTitle, setChosenTitle] = useState<string | null>(null);

  const factoryOnForViewer =
    info !== "loading" && info.factory_available === true && isFeatureEnabled(info, "factory");
  const showFactoryIdeas = factoryOnForViewer && isFeatureEnabled(info, "factory_home_ideas");

  const reportHeight = useCallback((height: number, available: boolean) => {
    const rounded = Math.max(0, Math.ceil(height));
    const prev = lastReportedRef.current;
    if (prev && prev.height === rounded && prev.available === available) return;
    lastReportedRef.current = { height: rounded, available };
    postNativeHost({ type: "embeddedHeight", height: rounded, available });
  }, []);

  useEffect(() => {
    const w = window as unknown as {
      __omnigentSetChosenIdea?: (title: string | null) => void;
    };
    w.__omnigentSetChosenIdea = (title: string | null) => {
      setChosenTitle(typeof title === "string" && title.length > 0 ? title : null);
    };
    return () => {
      delete w.__omnigentSetChosenIdea;
    };
  }, []);

  useLayoutEffect(() => {
    if (!showFactoryIdeas) {
      if (info !== "loading") reportHeight(0, false);
      return;
    }
    const el = containerRef.current;
    if (!el) return;
    const measure = () => {
      const rect = el.getBoundingClientRect();
      reportHeight(Math.max(rect.height, el.scrollHeight), true);
    };
    measure();
    const raf = window.requestAnimationFrame(measure);
    const observer = typeof ResizeObserver === "undefined" ? null : new ResizeObserver(measure);
    observer?.observe(el);
    window.addEventListener("resize", measure);
    return () => {
      window.cancelAnimationFrame(raf);
      observer?.disconnect();
      window.removeEventListener("resize", measure);
    };
  }, [info, reportHeight, showFactoryIdeas]);

  const handleChooseIdea = useCallback((idea: HomeIdea) => {
    setChosenTitle(idea.title);
    postNativeHost({
      type: "chooseNewSessionIdea",
      title: idea.title,
      prompt: idea.prompt,
    });
  }, []);

  const handleChooseCustom = useCallback((idea: HomeProjectIdea) => {
    setChosenTitle(idea.title);
    postNativeHost({
      type: "chooseNewSessionIdea",
      title: idea.title,
      prompt: "",
    });
  }, []);

  return (
    <>
      <style data-omnigent-new-session-ideas-embed="true">{EMBED_STYLE}</style>
      {showFactoryIdeas ? (
        <div ref={containerRef} className="new-session-home embedded-new-session-ideas">
          <RenderErrorBoundary name="Factory ideas" fallback={null}>
            <FactoryHomeIdeas
              chosenTitle={chosenTitle}
              onChooseIdea={handleChooseIdea}
              onChooseCustom={handleChooseCustom}
            />
          </RenderErrorBoundary>
        </div>
      ) : null}
    </>
  );
}
