import Constants from "expo-constants";
import { useCallback, useEffect, useRef, useState } from "react";
import { AppState, BackHandler, Linking, Platform, StatusBar } from "react-native";
import { SafeAreaProvider } from "react-native-safe-area-context";

import Race, { type RaceStatus } from "./modules/race";
import { BeforeScreen } from "./src/before-screen.tsx";
import { codeOfLink, showCode } from "./src/code.ts";
import { DetailsScreen } from "./src/details-screen.tsx";
import { LinkScreen } from "./src/link-screen.tsx";
import { pair, PAIR_ERRORS } from "./src/pair.ts";
import { RaceScreen } from "./src/race-screen.tsx";
import { ENDED, onLink, screenOf } from "./src/screen.ts";
import { nameOf, readSession } from "./src/session.ts";
import { shareReport } from "./src/share.ts";
import { Button, Page, Push, Say } from "./src/ui.tsx";

const SYSTEM = Platform.OS === "ios" ? "iOS" : "Android";
const release = Platform.OS === "android" ? Platform.constants.Release : Platform.Version;

/** The native status once a second, and only while somebody is looking. */
function useRaceStatus(): [RaceStatus, () => void] {
  const [status, setStatus] = useState(() => Race.status());
  const refresh = useCallback(() => setStatus(Race.status()), []);
  useEffect(() => {
    const timer = setInterval(() => {
      if (AppState.currentState === "active") refresh();
    }, 1000);
    const listener = AppState.addEventListener("change", refresh);
    return () => {
      clearInterval(timer);
      listener.remove();
    };
  }, [refresh]);
  return [status, refresh];
}

function Screens() {
  const [status, refresh] = useRaceStatus();
  const [details, setDetails] = useState(false);
  const [greeting, setGreeting] = useState(false);
  const [code, setCode] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  /** The code of a link that was opened with this phone already linked. */
  const [offered, setOffered] = useState<string | null>(null);

  const linking = useRef(false);
  const link = useCallback(async (wanted: string) => {
    if (linking.current) return;
    linking.current = true;
    setBusy(true);
    setError(null);
    const address = String(Constants.expoConfig?.extra?.liveUrl);
    const answer = await pair(address, wanted, { platform: Platform.OS, app: Race.status().version, os: `${SYSTEM} ${release}`.slice(0, 24) });
    if ("error" in answer) {
      setError(PAIR_ERRORS[answer.error]);
    } else {
      try {
        await Race.link(address, answer.key, answer.session, wanted);
        setCode("");
        setGreeting(true);
      } catch {
        // The phone's own safe has failed. The code is spent by now.
        setError("Este móvil no ha podido guardar el enlace: pide otro código.");
      }
    }
    linking.current = false;
    setBusy(false);
    refresh();
  }, [refresh]);

  useEffect(() => {
    const open = (url: string | null | undefined) => {
      const found = codeOfLink(url ?? null);
      const what = onLink(Race.status(), found);
      if (found === null || what === "ignore") return;
      setError(null);
      setDetails(false);
      if (what === "ask") return setOffered(found);
      setCode(found);
      void link(found);
    };
    void Linking.getInitialURL().then(open);
    const listener = Linking.addEventListener("url", ({ url }) => open(url));
    return () => listener.remove();
  }, [link]);

  const screen = screenOf(status, { details, greeting });
  useEffect(() => {
    if (screen !== "details") return;
    const listener = BackHandler.addEventListener("hardwareBackPress", () => {
      setDetails(false);
      return true;
    });
    return () => listener.remove();
  }, [screen]);

  /** Does it and shows at once what came of it. */
  const then = (action: Promise<void>) => void action.finally(refresh);
  const session = readSession(status.session);
  const share = status.hasLog ? () => void shareReport(session?.label ?? null) : null;

  if (screen === "details") return <DetailsScreen status={status} onBack={() => setDetails(false)} onShare={share} />;
  if (screen === "race") {
    return <RaceScreen status={status} session={session} onDetails={() => setDetails(true)} onStop={() => then(Race.stop())} />;
  }
  if (screen === "link" || session === null) {
    const notice = error ?? (status.ended && ENDED[status.ended]);
    const write = (typed: string) => {
      setCode(typed);
      setError(null);
    };
    return <LinkScreen code={code} onCode={write} onLink={() => void link(code)} busy={busy} notice={notice} onShare={share} />;
  }
  if (screen === "linked") {
    return (
      <Page>
        <Push />
        <Say as="sub">Móvil enlazado</Say>
        <Say as="big" accessibilityLiveRegion="polite">{nameOf(session)}</Say>
        <Push />
        <Button title="Seguir" kind="go" size="huge" onPress={() => setGreeting(false)} />
      </Page>
    );
  }
  return (
    <BeforeScreen
      status={status}
      session={session}
      onStart={() => then(Race.start())}
      onUnlink={() => then(Race.unlink())}
      onDetails={() => setDetails(true)}
      onShare={share}
      question={offered === null ? null : {
        busy,
        text: error ?? `Este móvil ya está enlazado con ${nameOf(session)}. ¿Enlazarlo con el código ${showCode(offered)}?`,
        onNo: () => {
          setOffered(null);
          setError(null);
        },
        onYes: () => void link(offered).then(() => setOffered((one) => (Race.status().code === one ? null : one))),
      }}
    />
  );
}

export default function App() {
  return (
    <SafeAreaProvider>
      <StatusBar barStyle="dark-content" />
      <Screens />
    </SafeAreaProvider>
  );
}
