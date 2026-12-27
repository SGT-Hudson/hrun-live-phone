import type { ExpoConfig } from "expo/config";
import { withAndroidManifest, type ConfigPlugin } from "expo/config-plugins";

/**
 * The real app only talks to live.hudsn.app. With `PHONE_TEST_URL=http://10.0.2.2:3100` at build time it is
 * another app, with its own name and id, that talks to that address: a test build can never be taken for
 * the real one, nor take its place on a phone.
 */
const testUrl = process.env.PHONE_TEST_URL || null;
const name = testUrl ? "HRun Live (prueba)" : "HRun Live";
const id = testUrl ? "app.hudsn.live.voz7k.prueba" : "app.hudsn.live.voz7k";

/** Plain http, for a server on the same computer. The real app does not carry it. */
const withCleartext: ConfigPlugin = (config) =>
  withAndroidManifest(config, (one) => {
    const application = one.modResults.manifest.application?.[0];
    if (application) application.$["android:usesCleartextTraffic"] = "true";
    return one;
  });

const weights = [
  { weight: 400, file: "400Regular/Rubik_400Regular.ttf" },
  { weight: 500, file: "500Medium/Rubik_500Medium.ttf" },
  { weight: 600, file: "600SemiBold/Rubik_600SemiBold.ttf" },
  { weight: 700, file: "700Bold/Rubik_700Bold.ttf" },
].map(({ weight, file }) => ({ weight, path: `node_modules/@expo-google-fonts/rubik/${file}` }));

const config: ExpoConfig = {
  name,
  slug: "hrun-live-voz",
  version: "0.10.0",
  scheme: "hrunlive",
  orientation: "portrait",
  platforms: ["android", "ios"],
  // Always light: it is read in full sun.
  userInterfaceStyle: "light",
  backgroundColor: "#F0EFEB",
  icon: "./assets/icon.png",
  extra: { liveUrl: testUrl ?? "https://live.hudsn.app" },
  plugins: [
    [
      "expo-font",
      {
        android: { fonts: [{ fontFamily: "Rubik", fontDefinitions: weights }] },
        ios: { fonts: weights.map(({ path }) => path) },
      },
    ],
  ],
  android: {
    package: id,
    versionCode: 3,
    allowBackup: false,
    adaptiveIcon: {
      foregroundImage: "./assets/adaptive.png",
      monochromeImage: "./assets/adaptive-one.png",
      backgroundColor: "#F0EFEB",
    },
    blockedPermissions: [
      "android.permission.SYSTEM_ALERT_WINDOW",
      "android.permission.READ_EXTERNAL_STORAGE",
      "android.permission.WRITE_EXTERNAL_STORAGE",
      "android.permission.VIBRATE",
    ],
  },
  ios: {
    bundleIdentifier: id,
    supportsTablet: false,
    infoPlist: {
      UIBackgroundModes: ["location", "audio"],
      NSLocationWhenInUseUsageDescription: "Solo para que la app siga despierta con la pantalla bloqueada. No se envía ni se guarda.",
      ITSAppUsesNonExemptEncryption: false,
      ...(testUrl ? { NSAppTransportSecurity: { NSAllowsLocalNetworking: true } } : {}),
    },
  },
};

export default testUrl ? withCleartext(config) : config;
