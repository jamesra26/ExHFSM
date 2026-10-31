import { LuaFactory } from 'wasmoon';
import { readFileSync, readdirSync } from 'node:fs';
import { resolve, dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const factory = new LuaFactory();
for (const folder of ['shared/core', 'config', 'tests', 'server', 'client']) {
  for (const file of readdirSync(join(root, folder))) {
    if (file.endsWith('.lua')) await factory.mountFile(`/hfsm/${folder}/${file}`, readFileSync(join(root, folder, file), 'utf8'));
  }
}
const lua = await factory.createEngine();
try {
  await lua.doString(`package.path = '/hfsm/?.lua;' .. package.path`);
  await lua.doFile(`/hfsm/tests/${process.argv[2] || 'core.lua'}`);
} finally { lua.global.close(); }
