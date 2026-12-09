#!/usr/bin/env bun

import { createProgram } from "./cli";
import { checkForUpdate } from "./update-check";
import packageJson from "../package.json";

checkForUpdate(packageJson.version);

const program = createProgram();
await program.parse();
