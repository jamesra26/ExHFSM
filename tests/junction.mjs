import { symlinkSync } from 'node:fs';
symlinkSync(process.argv[2], process.argv[3], 'junction');
