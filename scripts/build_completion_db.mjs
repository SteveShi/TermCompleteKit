#!/usr/bin/env node
/**
 * Compiles MIT-licensed Fig autocomplete TypeScript specs into a compact,
 * zero-runtime SQLite database (`completions.sqlite`) plus optional gzipped
 * release archive and SHA-256 manifest (`completions-manifest.json`).
 *
 * Uses only Node.js built-ins (node:module stripTypeScriptTypes + node:sqlite).
 */

import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";
import zlib from "node:zlib";
import crypto from "node:crypto";
import { stripTypeScriptTypes } from "node:module";
import { DatabaseSync } from "node:sqlite";

function parseArgs(argv) {
  const args = {
    src: "/tmp/fig-autocomplete-src/src",
    out: path.resolve("Sources/TermCompleteKitCore/Resources/completions.sqlite"),
    releaseDir: null,
    version: new Date().toISOString().slice(0, 10),
    sourceRepo: "withfig/autocomplete",
    downloadBaseUrl:
      "https://github.com/SteveShi/TermCompleteKit/releases/download/specs-latest",
  };
  for (let i = 2; i < argv.length; i++) {
    const k = argv[i];
    const v = argv[i + 1];
    if (k === "--src" && v) {
      args.src = path.resolve(v);
      i++;
    } else if (k === "--out" && v) {
      args.out = path.resolve(v);
      i++;
    } else if (k === "--release-dir" && v) {
      args.releaseDir = path.resolve(v);
      i++;
    } else if (k === "--version" && v) {
      args.version = v;
      i++;
    } else if (k === "--download-base-url" && v) {
      args.downloadBaseUrl = v;
      i++;
    }
  }
  return args;
}

const STUB_GENERATORS = {
  ai: () => ({ __tcGenerator: "none" }),
  filepaths: (opts = {}) => {
    const exts = Array.isArray(opts?.extensions) ? opts.extensions : [];
    const onlyFolders = opts?.suggestFolders === "only";
    return {
      __tcGenerator: onlyFolders ? "folders" : "filepaths",
      extensions: exts,
    };
  },
  keyValue: () => ({ __tcGenerator: "none" }),
  keyValueList: () => ({ __tcGenerator: "none" }),
  valueList: () => ({ __tcGenerator: "none" }),
};

const STUB_SHARED = new Proxy(
  {},
  {
    get(_target, prop) {
      if (prop === "__esModule") return true;
      return (..._args) => ({ __tcGenerator: "none" });
    },
  }
);

function createStubModule(specifier) {
  if (specifier === "@fig/autocomplete-generators") {
    return STUB_GENERATORS;
  }
  if (specifier.startsWith("@fig/")) {
    return STUB_SHARED;
  }
  return new Proxy(
    {},
    {
      get(_target, prop) {
        if (prop === "__esModule") return true;
        if (prop === "default") return {};
        return () => ({});
      },
    }
  );
}

/**
 * Lightweight ESM -> CommonJS rewrite after stripTypeScriptTypes so Fig spec
 * modules can run inside an isolated vm context without bundlers.
 */
function transformEsmToCjs(tsSource, filename) {
  let code = stripTypeScriptTypes(tsSource, { mode: "strip" });

  // Remove pure side-effect imports
  code = code.replace(/^\s*import\s+["']([^"']+)["']\s*;?\s*$/gm, "");

  // import * as Foo from "bar"
  code = code.replace(
    /^\s*import\s+\*\s+as\s+([A-Za-z_$][\w$]*)\s+from\s+["']([^"']+)["']\s*;?/gm,
    'const $1 = __require("$2");'
  );

  // import Default, { a, b as c } from "bar"
  code = code.replace(
    /^\s*import\s+([A-Za-z_$][\w$]*)\s*,\s*\{([\s\S]*?)\}\s*from\s+["']([^"']+)["']\s*;?/gm,
    (_m, defName, named, spec) => {
      const destruct = named.replace(/\bas\b/g, ":");
      return `const __mod_${defName} = __require("${spec}"); const ${defName} = __mod_${defName}?.default ?? __mod_${defName}; const {${destruct}} = __mod_${defName};`;
    }
  );

  // import { a, b as c } from "bar"
  code = code.replace(
    /^\s*import\s+\{([\s\S]*?)\}\s*from\s+["']([^"']+)["']\s*;?/gm,
    (_m, named, spec) => {
      const destruct = named.replace(/\bas\b/g, ":");
      return `const {${destruct}} = __require("${spec}");`;
    }
  );

  // import Default from "bar"
  code = code.replace(
    /^\s*import\s+([A-Za-z_$][\w$]*)\s+from\s+["']([^"']+)["']\s*;?/gm,
    'const __mod_$1 = __require("$2"); const $1 = __mod_$1?.default ?? __mod_$1;'
  );

  // export default ...
  code = code.replace(/^\s*export\s+default\s+/gm, "module.exports.default = ");

  // export const/let/var/function/class
  code = code.replace(
    /^\s*export\s+(const|let|var)\s+([A-Za-z_$][\w$]*)/gm,
    (_m, kw, name) => `${kw} ${name}`
  );
  code = code.replace(
    /^\s*export\s+(async\s+)?function\s+([A-Za-z_$][\w$]*)/gm,
    (_m, asyncKw, name) => `${asyncKw ?? ""}function ${name}`
  );
  code = code.replace(
    /^\s*export\s+\{([\s\S]*?)\}\s*;?/gm,
    (_m, names) => {
      return names
        .split(",")
        .map((s) => s.trim())
        .filter(Boolean)
        .map((entry) => {
          const parts = entry.split(/\s+as\s+/);
          const local = parts[0].trim();
          const exported = (parts[1] ?? local).trim();
          return `try { module.exports.${exported} = ${local}; } catch {}`;
        })
        .join("\n");
    }
  );

  // Collect top-level exported const/function names via regex so sibling imports work
  const exportedDeclNames = [];
  for (const m of tsSource.matchAll(
    /^\s*export\s+(?:const|let|var|(?:async\s+)?function)\s+([A-Za-z_$][\w$]*)/gm
  )) {
    exportedDeclNames.push(m[1]);
  }
  if (exportedDeclNames.length > 0) {
    code +=
      "\n" +
      exportedDeclNames
        .map((n) => `try { module.exports.${n} = ${n}; } catch {}`)
        .join("\n");
  }

  return code;
}

function createModuleLoader(srcRoot) {
  const cache = new Map();

  function resolveFile(fromDir, specifier) {
    const base = path.resolve(fromDir, specifier);
    const candidates = [
      base,
      `${base}.ts`,
      `${base}.js`,
      path.join(base, "index.ts"),
      path.join(base, "index.js"),
    ];
    for (const c of candidates) {
      if (fs.existsSync(c) && fs.statSync(c).isFile()) {
        return c;
      }
    }
    return null;
  }

  function loadModule(filePath, depth = 0) {
    if (depth > 12) return {};
    if (cache.has(filePath)) return cache.get(filePath);

    const mod = { exports: {} };
    cache.set(filePath, mod.exports);

    const raw = fs.readFileSync(filePath, "utf8");
    const cjs = transformEsmToCjs(raw, filePath);
    const dir = path.dirname(filePath);

    const __require = (specifier) => {
      if (specifier.startsWith(".") || specifier.startsWith("/")) {
        const resolved = resolveFile(dir, specifier);
        if (resolved) {
          return loadModule(resolved, depth + 1);
        }
        return {};
      }
      return createStubModule(specifier);
    };

    const sandbox = {
      module: mod,
      exports: mod.exports,
      __require,
      console: { log() {}, warn() {}, error() {} },
      URL,
      URLSearchParams,
      RegExp,
      Map,
      Set,
      Object,
      Array,
      String,
      Number,
      Boolean,
      JSON,
      Math,
      Date,
      Error,
      process: { env: {}, platform: "darwin" },
    };

    vm.runInNewContext(cjs, sandbox, { filename: filePath, timeout: 500 });
    cache.set(filePath, mod.exports);
    return mod.exports;
  }

  return { loadModule };
}

function toArray(value) {
  if (value == null) return [];
  return Array.isArray(value) ? value : [value];
}

function cleanString(value, maxLen = 300) {
  if (typeof value !== "string") return "";
  const cleaned = value.replace(/\s+/g, " ").trim();
  return cleaned.length > maxLen ? cleaned.slice(0, maxLen) : cleaned;
}

function inferGeneratorKind(gen, commandName) {
  if (!gen || typeof gen !== "object") return null;
  if (typeof gen.__tcGenerator === "string" && gen.__tcGenerator !== "none") {
    return gen.__tcGenerator;
  }
  const tpl = toArray(gen.template);
  if (tpl.includes("folders") && !tpl.includes("filepaths")) return "folders";
  if (tpl.includes("filepaths")) return "filepaths";
  if (tpl.includes("history")) return "history";

  let scriptStr = "";
  if (Array.isArray(gen.script)) {
    scriptStr = gen.script.join(" ");
  } else if (typeof gen.script === "string") {
    scriptStr = gen.script;
  } else if (typeof gen.script === "function") {
    scriptStr = String(gen.script);
  }
  const lower = scriptStr.toLowerCase();

  if (lower.includes("git") && (lower.includes("branch") || lower.includes("for-each-ref") || lower.includes("refs/heads"))) {
    return "git_branches";
  }
  if (lower.includes("git") && lower.includes("remote")) {
    return "git_remotes";
  }
  if (lower.includes("git") && lower.includes("status")) {
    return "git_status_files";
  }
  if (lower.includes("git") && lower.includes("tag")) {
    return "git_tags";
  }
  if (lower.includes("docker") && lower.includes(" ps")) {
    return "docker_containers";
  }
  if (lower.includes("docker") && lower.includes("images")) {
    return "docker_images";
  }
  if (lower.includes("package.json")) {
    return "npm_scripts";
  }
  if (lower.includes("makefile") || commandName === "make") {
    return "make_targets";
  }
  if (lower.includes(".ssh/config") || commandName === "ssh" || commandName === "scp" || commandName === "sftp") {
    return "ssh_hosts";
  }
  return null;
}

function normalizeArgs(rawArgs, commandName) {
  const result = [];
  for (const arg of toArray(rawArgs)) {
    if (!arg || typeof arg !== "object") continue;
    const templates = toArray(arg.template).filter((t) => typeof t === "string");
    const generators = [];
    for (const g of toArray(arg.generators)) {
      const kind = inferGeneratorKind(g, commandName);
      if (kind && !generators.includes(kind)) generators.push(kind);
    }
    if (templates.includes("filepaths") && !generators.includes("filepaths")) {
      generators.push("filepaths");
    }
    if (templates.includes("folders") && !generators.includes("folders")) {
      generators.push("folders");
    }
    if (templates.includes("history") && !generators.includes("history")) {
      generators.push("history");
    }

    const suggestions = [];
    for (const s of toArray(arg.suggestions)) {
      if (typeof s === "string") {
        const name = cleanString(s, 120);
        if (name) suggestions.push({ name, description: "" });
      } else if (s && typeof s === "object") {
        for (const n of toArray(s.name)) {
          const name = cleanString(n, 120);
          if (name) {
            suggestions.push({
              name,
              description: cleanString(s.description, 200),
            });
          }
        }
      }
      if (suggestions.length >= 64) break;
    }

    result.push({
      name: cleanString(arg.name, 80),
      description: cleanString(arg.description, 200),
      isOptional: Boolean(arg.isOptional),
      isVariadic: Boolean(arg.isVariadic),
      generators,
      suggestions,
    });
  }
  return result;
}

function buildDatabase(opts) {
  const srcRoot = opts.src;
  if (!fs.existsSync(srcRoot)) {
    throw new Error(`Fig autocomplete source directory not found: ${srcRoot}`);
  }

  fs.mkdirSync(path.dirname(opts.out), { recursive: true });
  if (fs.existsSync(opts.out)) fs.unlinkSync(opts.out);

  const db = new DatabaseSync(opts.out);
  db.exec(`
    PRAGMA page_size = 4096;
    PRAGMA journal_mode = MEMORY;
    PRAGMA synchronous = OFF;

    CREATE TABLE metadata (
      key TEXT PRIMARY KEY,
      value TEXT NOT NULL
    );
    CREATE TABLE commands (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      name TEXT NOT NULL UNIQUE,
      description TEXT NOT NULL DEFAULT ''
    );
    CREATE TABLE subcommands (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      command_id INTEGER NOT NULL,
      parent_path TEXT NOT NULL DEFAULT '',
      name TEXT NOT NULL,
      description TEXT NOT NULL DEFAULT '',
      args_json TEXT,
      FOREIGN KEY (command_id) REFERENCES commands(id)
    );
    CREATE TABLE options (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      command_id INTEGER NOT NULL,
      subcommand_path TEXT NOT NULL DEFAULT '',
      names_json TEXT NOT NULL,
      description TEXT NOT NULL DEFAULT '',
      args_json TEXT,
      is_repeatable INTEGER NOT NULL DEFAULT 0,
      is_persistent INTEGER NOT NULL DEFAULT 0,
      FOREIGN KEY (command_id) REFERENCES commands(id)
    );
    CREATE TABLE command_args (
      command_id INTEGER PRIMARY KEY,
      args_json TEXT NOT NULL,
      FOREIGN KEY (command_id) REFERENCES commands(id)
    );
  `);

  const insertCmd = db.prepare(
    "INSERT OR IGNORE INTO commands (name, description) VALUES (?, ?)"
  );
  const selectCmdId = db.prepare("SELECT id FROM commands WHERE name = ?");
  const insertCmdArgs = db.prepare(
    "INSERT OR REPLACE INTO command_args (command_id, args_json) VALUES (?, ?)"
  );
  const insertSub = db.prepare(
    "INSERT INTO subcommands (command_id, parent_path, name, description, args_json) VALUES (?, ?, ?, ?, ?)"
  );
  const insertOpt = db.prepare(
    "INSERT INTO options (command_id, subcommand_path, names_json, description, args_json, is_repeatable, is_persistent) VALUES (?, ?, ?, ?, ?, ?, ?)"
  );

  const loader = createModuleLoader(srcRoot);
  const entries = fs.readdirSync(srcRoot, { withFileTypes: true });

  let loadedCount = 0;
  let failedCount = 0;
  let subcommandCount = 0;
  let optionCount = 0;
  const seenCommands = new Set();

  function ingestOptions(commandId, commandName, subPath, rawOptions) {
    for (const opt of toArray(rawOptions)) {
      if (!opt || typeof opt !== "object") continue;
      const names = toArray(opt.name)
        .map((n) => cleanString(n, 80))
        .filter(Boolean);
      if (names.length === 0) continue;
      const desc = cleanString(opt.description, 240);
      const args = normalizeArgs(opt.args, commandName);
      insertOpt.run(
        commandId,
        subPath,
        JSON.stringify(names),
        desc,
        args.length > 0 ? JSON.stringify(args) : null,
        opt.isRepeatable ? 1 : 0,
        opt.isPersistent ? 1 : 0
      );
      optionCount++;
    }
  }

  function ingestSubcommands(commandId, commandName, parentPath, rawSubs, depth = 0) {
    if (depth > 5) return;
    for (const sub of toArray(rawSubs)) {
      if (!sub || typeof sub !== "object") continue;
      const names = toArray(sub.name)
        .map((n) => cleanString(n, 80))
        .filter(Boolean);
      if (names.length === 0) continue;
      const desc = cleanString(sub.description, 240);
      const args = normalizeArgs(sub.args, commandName);
      const argsJson = args.length > 0 ? JSON.stringify(args) : null;

      for (const name of names) {
        insertSub.run(commandId, parentPath, name, desc, argsJson);
        subcommandCount++;
        const nextPath = parentPath ? `${parentPath}/${name}` : name;
        if (sub.options) {
          ingestOptions(commandId, commandName, nextPath, sub.options);
        }
        if (sub.subcommands) {
          ingestSubcommands(commandId, commandName, nextPath, sub.subcommands, depth + 1);
        }
      }
    }
  }

  db.exec("BEGIN");
  for (const entry of entries) {
    let specFile = null;
    if (entry.isFile() && entry.name.endsWith(".ts") && !entry.name.endsWith(".d.ts")) {
      specFile = path.join(srcRoot, entry.name);
    } else if (entry.isDirectory()) {
      const idx = path.join(srcRoot, entry.name, "index.ts");
      if (fs.existsSync(idx)) specFile = idx;
    }
    if (!specFile) continue;

    try {
      const mod = loader.loadModule(specFile);
      const spec = mod?.default ?? mod;
      if (!spec || typeof spec !== "object" || !spec.name) {
        failedCount++;
        continue;
      }
      const names = toArray(spec.name)
        .map((n) => cleanString(n, 80))
        .filter(Boolean);
      if (names.length === 0) {
        failedCount++;
        continue;
      }

      const description = cleanString(spec.description, 240);
      for (const cmdName of names) {
        if (seenCommands.has(cmdName)) continue;
        seenCommands.add(cmdName);
        insertCmd.run(cmdName, description);
        const row = selectCmdId.get(cmdName);
        if (!row) continue;
        const cmdId = Number(row.id);

        const rootArgs = normalizeArgs(spec.args, cmdName);
        if (rootArgs.length > 0) {
          insertCmdArgs.run(cmdId, JSON.stringify(rootArgs));
        }
        if (spec.options) {
          ingestOptions(cmdId, cmdName, "", spec.options);
        }
        if (spec.subcommands) {
          ingestSubcommands(cmdId, cmdName, "", spec.subcommands, 0);
        }
        loadedCount++;
      }
    } catch {
      failedCount++;
    }
  }

  const insertMeta = db.prepare(
    "INSERT OR REPLACE INTO metadata (key, value) VALUES (?, ?)"
  );
  insertMeta.run("schema_version", "1");
  insertMeta.run("spec_version", opts.version);
  insertMeta.run("source_repo", opts.sourceRepo);
  insertMeta.run("command_count", String(loadedCount));
  insertMeta.run("subcommand_count", String(subcommandCount));
  insertMeta.run("option_count", String(optionCount));
  insertMeta.run("built_at", new Date().toISOString());

  db.exec(`
    CREATE INDEX idx_commands_name ON commands(name);
    CREATE INDEX idx_subcommands_lookup ON subcommands(command_id, parent_path);
    CREATE INDEX idx_options_lookup ON options(command_id, subcommand_path);
  `);
  db.exec("COMMIT");
  db.exec("PRAGMA journal_mode = DELETE;");
  db.exec("VACUUM;");
  db.close();

  const rawBytes = fs.readFileSync(opts.out);
  const rawSha = crypto.createHash("sha256").update(rawBytes).digest("hex");

  console.log(
    `Built ${opts.out}: ${loadedCount} commands, ${subcommandCount} subcommands, ${optionCount} options (${failedCount} skipped), ${(rawBytes.length / 1024 / 1024).toFixed(2)} MB`
  );

  if (opts.releaseDir) {
    fs.mkdirSync(opts.releaseDir, { recursive: true });
    const gzBytes = zlib.gzipSync(rawBytes, { level: 9 });
    const gzSha = crypto.createHash("sha256").update(gzBytes).digest("hex");
    const gzPath = path.join(opts.releaseDir, "completions.sqlite.gz");
    fs.writeFileSync(gzPath, gzBytes);

    const manifest = {
      schemaVersion: 1,
      version: opts.version,
      sourceRepo: opts.sourceRepo,
      commandCount: loadedCount,
      subcommandCount,
      optionCount,
      builtAt: new Date().toISOString(),
      assetURL: `${opts.downloadBaseUrl}/completions.sqlite.gz`,
      gzipSha256: gzSha,
      sqliteSha256: rawSha,
      gzipBytes: gzBytes.length,
      sqliteBytes: rawBytes.length,
    };
    const manifestPath = path.join(opts.releaseDir, "completions-manifest.json");
    fs.writeFileSync(manifestPath, JSON.stringify(manifest, null, 2) + "\n");
    console.log(
      `Release artifacts written to ${opts.releaseDir}: gzip=${(gzBytes.length / 1024 / 1024).toFixed(2)} MB, sha256=${gzSha}`
    );
  }
}

buildDatabase(parseArgs(process.argv));
