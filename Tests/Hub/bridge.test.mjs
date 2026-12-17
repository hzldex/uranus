import { test } from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import {
  mkdtempSync,
  rmSync,
  writeFileSync,
  readFileSync,
  mkdirSync,
} from "node:fs";
import { join } from "node:path";
import { tmpdir } from "node:os";
import { fileURLToPath } from "node:url";

const folder = fileURLToPath(
  new URL("../../Sources/Uranus/SessionHub/", import.meta.url),
);
test("isolated WebKit bridge persists grouping and rejects arbitrary commands", (t) => {
  const home = mkdtempSync(join(tmpdir(), "uranus-fixture-"));
  t.after(() => rmSync(home, { recursive: true, force: true }));
  const id = "00000000-0000-4000-8000-000000000001";
  const cli = join(home, "fake-codex");
  writeFileSync(
    cli,
    `#!/usr/bin/env node
const read = require("node:readline").createInterface({input:process.stdin});
read.on("line", line => {
 const {id,method,params}=JSON.parse(line);
 if (id===undefined) return;
 if (method==="thread/queue/add"){
  require("node:fs").appendFileSync(process.env.HOME+"/queued",JSON.stringify(params)+"\\n");
  console.log(JSON.stringify({id,result:{queuedSubmission:{id:"test",clientUserMessageId:params.clientUserMessageId}}}));return;
 }
 if (!["initialize","thread/list","thread/turns/list","skills/list","thread/queue/list"].includes(method)) process.exit(2);
 const thread={id:"${id}",cwd:"/fixture",name:"<b>Example</b>",updatedAt:42,preview:"Do not forward"};
 const data=method==="thread/list" && !params.sourceKinds && !params.sectionId ? [thread] : [];
 console.log(JSON.stringify({id,result:{data}}));
});`,
    { mode: 0o700 },
  );
  const settings = join(
    home,
    ".local/share/codex-session-hub/plugins/session-hub",
  );
  mkdirSync(settings, { recursive: true });
  writeFileSync(
    join(settings, ".mcp.json"),
    JSON.stringify({
      mcpServers: {
        "session-hub": {
          args: ["entry", "--id", id],
          command: "never-run",
          env: { SESSION_HUB_CODEX: "ignored" },
        },
      },
    }),
  );
  const input =
    [
      { method: "tree" },
      {
        method: "tree",
        action: {
          op: "setHub",
          id,
          enabled: true,
          revision: 0,
          notifyHub: true,
          language: "en",
        },
      },
      {
        method: "tree",
        action: { op: "setHub", id, enabled: false, revision: 0 },
      },
      { method: "turn/start" },
      { method: "tree" },
      { method: "archives" },
    ]
      .map((r) => JSON.stringify(r))
      .join("\n") + "\n";
  const result = spawnSync(process.execPath, [join(folder, "bridge.mjs")], {
    env: {
      HOME: home,
      CODEX_HOME: join(home, ".codex"),
      SESSION_HUB_CODEX: cli,
      PATH: process.env.PATH,
    },
    encoding: "utf8",
    timeout: 20000,
    input,
  });
  assert.equal(result.status, 0, result.stderr);
  const messages = result.stdout
    .trim()
    .split("\n")
    .map((line) => JSON.parse(line));
  assert.equal(messages[0].value.rows[0].hub, false);
  assert.equal(messages[1].value.rows[0].hub, true);
  assert.ok(messages[2].error);
  assert.equal(messages[3].error, "invalid");
  assert.equal(messages[4].value.rows[0].hub, true);
  assert.equal(messages[5].value[0].archived, true);
  assert.doesNotMatch(result.stdout, /Do not forward/);
  const message = JSON.parse(readFileSync(join(home, "queued"), "utf8"));
  assert.equal(message.threadId, id);
  assert.ok(message.input[0].text.startsWith("Initialize Hub"));
  assert.doesNotMatch(message.input[0].text, /Do not forward|Example/);
});
test("embedded page parses and needs no network access", () => {
  const page = readFileSync(join(folder, "tree.html"), "utf8");
  assert.match(page, /connect-src 'none'/);
  assert.doesNotMatch(page, /\bfetch\(|<script src=/);
  new Function(page.match(/<script>([\s\S]*?)<\/script>/)[1]);
});
