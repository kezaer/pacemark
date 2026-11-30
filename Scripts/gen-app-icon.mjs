#!/usr/bin/env node
// Keep the Node entry point on the same artwork and icon grid as the shell generator.
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";

const script = fileURLToPath(new URL("./generate-app-icon.sh", import.meta.url));
const result = spawnSync(script, process.argv.slice(2), { stdio: "inherit" });
if (result.error) throw result.error;
process.exitCode = result.status ?? 1;
