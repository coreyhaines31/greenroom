import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { z } from "zod";
import { runGreenRoom, SESSION_NAME } from "./cli.js";
import { registerFeedbackTool } from "./feedback.js";
import { shapeDevices, shapeHistory, shapeMicTests, shapeSetups, shapeStatus } from "./shape.js";

const VERSION = "0.2.0";

const server = new McpServer(
  { name: "greenroom", version: VERSION },
  {
    instructions:
      "Green Room checks this Mac's camera, microphone, and speakers: which ones are in use, whether they match " +
      "the person's saved setup, and why a device is missing. These tools only read device settings. They never " +
      "turn on the camera or listen to the mic, so they can't tell whether a mic is picking up sound or what the " +
      "camera sees; for that, the person opens Green Room's panel. mic_tests reads mic tests the person already " +
      "recorded in Green Room: what each mic's clip measured and where the clips are saved. It can't record one. " +
      "Times are UTC. Green Room doesn't check CPU, memory, general disk space, or AI usage limits. If tools from " +
      "Spare (CPU and memory), Disk Forecast (disk space), or Fuel Gauge (AI usage limits) are available here, use " +
      "them; otherwise say Green Room can't check that.",
  },
);

const readOnly = {
  readOnlyHint: true,
  destructiveHint: false,
  idempotentHint: true,
  openWorldHint: false,
} as const;

function reply(result: { ok: boolean; text: string }) {
  return {
    content: [{ type: "text" as const, text: result.text }],
    ...(result.ok ? {} : { isError: true }),
  };
}

server.registerTool(
  "av_status",
  {
    title: "Camera, mic, and speaker check",
    description:
      "Which camera, mic, and speaker are in use, which apps are using them (live_in), and anything to fix: " +
      "the wrong mic or speaker selected, a setup device not connected, the mic muted or at zero volume, or " +
      "AirPods stuck in low-quality call mode. problem is true when something needs fixing; then tell the person " +
      "each problem's message and advice. Use for 'is my mic working?', 'am I ready for my call?', or 'why can't " +
      "they hear me?'. Set recording to true before recording a video or podcast: it adds camera resolution, mic " +
      "sample rate, free disk space, and power, and problem is also true if any of those would spoil a recording. " +
      "Reads settings only; it can't hear the mic or see the camera picture, and it doesn't check general disk " +
      "space, CPU, or memory.",
    inputSchema: {
      recording: z.boolean().default(false).describe("Also check camera format, mic quality, disk, and power."),
    },
    annotations: { ...readOnly, title: "Camera, mic, and speaker check" },
  },
  async ({ recording }) => {
    const result = await runGreenRoom(recording ? ["status", "--recording"] : ["status"]);
    return reply(result.ok ? shapeStatus(result.stdout, result.code) : result);
  },
);

server.registerTool(
  "list_devices",
  {
    title: "Connected cameras, mics, and speakers",
    description:
      "Every camera, mic, and speaker connected to this Mac, grouped by kind, with in_use on the selected mic " +
      "and speaker. not_connected lists devices that are usually here or were used on this Mac before but are " +
      "missing now, with why (not on USB at all, or on USB but not working) and what to try. Use for 'what mics " +
      "do I have?', 'is my webcam plugged in?', or 'why isn't my USB mic showing up?'.",
    inputSchema: {},
    annotations: { ...readOnly, title: "Connected cameras, mics, and speakers" },
  },
  async () => {
    const result = await runGreenRoom(["devices"]);
    return reply(result.ok ? shapeDevices(result.stdout) : result);
  },
);

server.registerTool(
  "device_history",
  {
    title: "Device history",
    description:
      "Recent plug-ins, unplugs, and switches of cameras, mics, and speakers, newest first (change is connected, " +
      "disconnected, or selected). Green Room records these while it's running. Use for 'did my mic disconnect " +
      "during the call?', 'when did my AirPods take over?', or 'what changed?'.",
    inputSchema: {
      limit: z.number().int().min(1).max(100).default(20).describe("How many events, 1-100. Default 20."),
    },
    annotations: { ...readOnly, title: "Device history" },
  },
  async ({ limit }) => {
    const result = await runGreenRoom(["history", "--limit", String(limit)]);
    return reply(result.ok ? shapeHistory(result.stdout, limit) : result);
  },
);

server.registerTool(
  "list_setups",
  {
    title: "Saved setups",
    description:
      "The person's saved setups (the camera, mic, and speaker they use in each place, like Desk or Studio), " +
      "how many of each setup's devices are connected, and which one fits what's plugged in now (fits). Use " +
      "for 'which setup am I on?' or 'what's in my Studio setup?'. Switching setups isn't available here: the " +
      "person can pick one in Green Room's menu.",
    inputSchema: {},
    annotations: { ...readOnly, title: "Saved setups" },
  },
  async () => {
    const result = await runGreenRoom(["setups"]);
    return reply(result.ok ? shapeSetups(result.stdout) : result);
  },
);

server.registerTool(
  "mic_tests",
  {
    title: "Saved mic tests",
    description:
      "Mic tests the person recorded in Green Room to compare microphones: the same few seconds of speech on " +
      "each mic, saved with measurements. Lists the tests newest first, or returns one when session is set. " +
      "Each clip has its mic's name, levels in dBFS (speech, noise floor, true peak), signal-to-noise in dB " +
      "(higher is cleaner), clipped samples, and each band's share of the speech energy in dB below the total " +
      "(low under 250 Hz, mid, high over 4 kHz, sibilance 5 to 9 kHz), so compare a band across mics. same_take " +
      "is true when every mic recorded at the same moment; when false, the person repeated the phrase for some " +
      "mics (see each clip's take), so small level differences are the speaker, not the mic. file is the clip " +
      "as recorded; matched_file is the same clip with match_gain_db applied so every mic's speech is equally " +
      "loud, which is the fair one to listen to. Use for 'which of my mics sounds best?' or 'compare my last " +
      "mic test'. This tool returns measurements and file paths, not audio: judge from the numbers and say so, " +
      "unless another tool here can open the WAV files. It never records; the person records a test in Green " +
      "Room (Compare, then Record a test) or with `greenroom mic-test record`.",
    inputSchema: {
      session: z
        .string()
        .regex(SESSION_NAME, "session is a test's name from this tool's list, like 20261210T031502Z, or latest.")
        .optional()
        .describe(
          "One test: a session value from the list, like 20261210T031502Z, or latest for the newest. Omit to " +
            "list every test.",
        ),
    },
    annotations: { ...readOnly, title: "Saved mic tests" },
  },
  async ({ session }) => {
    const result = await runGreenRoom(session ? ["mic-test", "show", session] : ["mic-test", "list"]);
    if (!result.ok && result.text.startsWith("Unknown command: mic-test")) {
      // An older Green Room answers with its whole usage text, which says nothing about what to do.
      return reply({
        ok: false,
        text: "This version of Green Room doesn't save mic tests. Update Green Room, then try again.",
      });
    }
    return reply(result.ok ? shapeMicTests(result.stdout) : result);
  },
);

registerFeedbackTool(server, VERSION);

await server.connect(new StdioServerTransport());
