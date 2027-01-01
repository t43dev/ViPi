import { hapTasks } from '@ohos/hvigor-ohos-plugin';
import { HvigorNode, HvigorPlugin } from '@ohos/hvigor';
import * as fs from 'fs';
import * as path from 'path';

// Dữ liệu bộ gõ (../../Resources) được chép vào rawfile/vipi lúc build, không lưu hai lần trong git (như bản Android).
// Mô hình gợi ý từ và nhận giọng nói không lưu trong git: scripts/suggest-models.sh, scripts/speech-models.sh.
const DATA: Record<string, string[]> = {
  vipi: ['vietnamese-syllables.txt', 'pinyin-words.bin', 'pinyin-abbrev.bin', 'bigram.bin', 's2t.bin',
    'autoswitch-vi.bin', 'autoswitch-en.bin', 'autoswitch-pairs.bin'],
  suggest: ['keep-words.txt', 'keep-words-chat.txt', 'SuggestEN.bin', 'SuggestNN.bin', 'SuggestVI.bin', 'SuggestVINN.bin'],
  speech: ['vi.tzf', 'zh.tzf', 'silero_vad.onnx'],
};

function vipiData(): HvigorPlugin {
  return {
    pluginId: 'vipiData',
    apply(node: HvigorNode): void {
      const module = node.getNodePath(); // harmony/entry
      const root = path.resolve(module, '../..');
      const sources = [process.env.VIPI_RESOURCES || path.join(root, 'Resources'),
        process.env.VIPI_SUGGEST_MODELS || path.join(root, 'build/suggest'),
        process.env.VIPI_SPEECH_MODELS || path.join(root, 'build/speech')];
      for (const folder of Object.keys(DATA)) {
        const dst = path.resolve(module, 'src/main/resources/rawfile', folder);
        fs.mkdirSync(dst, { recursive: true });
        for (const name of DATA[folder]) {
          const from = sources.map((s: string) => path.join(s, name)).find((f: string) => fs.existsSync(f));
          const to = path.join(dst, name);
          if (from === undefined) {
            if (fs.existsSync(to)) {
              continue;
            }
            throw new Error(`ViPi data file missing: ${folder}/${name} (scripts/suggest-models.sh, scripts/speech-models.sh)`);
          }
          const a = fs.statSync(from);
          if (fs.existsSync(to) && fs.statSync(to).size === a.size && fs.statSync(to).mtimeMs >= a.mtimeMs) {
            continue;
          }
          fs.copyFileSync(from, to);
        }
      }
    }
  };
}

export default {
  system: hapTasks,
  plugins: [vipiData()]
}
