import { existsSync, mkdirSync, readdirSync, rmSync } from 'fs';
export const fileIo = {
  accessSync: (path: string) => path.endsWith('/.complete') || existsSync(path),
  listFileSync: (dir: string) => readdirSync(dir),
  mkdirSync: (dir: string, recursive: boolean) => { mkdirSync(dir, { recursive }); },
  rmdirSync: (dir: string) => rmSync(dir, { recursive: true }),
  OpenMode: {},
};
