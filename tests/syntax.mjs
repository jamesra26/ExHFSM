import { LuaFactory } from 'wasmoon';
import { readdirSync, readFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const lua = await new LuaFactory().createEngine();
let count = 0;
async function check(folder) {
  for (const item of readdirSync(folder, { withFileTypes: true })) {
    if (['node_modules', '.cache', 'artifacts', 'dist'].includes(item.name)) continue;
    const path = join(folder, item.name);
    if (item.isDirectory()) await check(path);
    else if (item.name.endsWith('.lua')) {
      lua.global.set('syntaxSource', readFileSync(path, 'utf8'));
      lua.global.set('syntaxPath', path);
      await lua.doString('assert(load(syntaxSource, "@" .. syntaxPath))'); count++;
    }
  }
}
try { await check(root); console.log(`PASS Lua 5.4 syntax: ${count} files`); }
finally { lua.global.close(); }
