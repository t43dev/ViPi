import * as fs from 'fs';

export const sound = { file: '', released: 0 };
class Capturer {
  private data: ((b: ArrayBuffer) => void) | null = null;
  private timer: any = null;
  on(t: string, f: any) { if (t === 'readData') this.data = f; }
  async start() {
    const pcm = sound.file ? fs.readFileSync(sound.file).subarray(44) : Buffer.alloc(0);
    let at = 0;
    this.timer = setInterval(() => {
      const b = new ArrayBuffer(3200);
      new Uint8Array(b).set(pcm.subarray(at, at + 3200));
      at += 3200;
      this.data?.(b);
    }, 20);
  }
  async release() { clearInterval(this.timer); sound.released++; }
}
export const audio = {
  AudioSamplingRate: { SAMPLE_RATE_16000: 16000 }, AudioChannel: { CHANNEL_1: 1 },
  AudioSampleFormat: { SAMPLE_FORMAT_S16LE: 1 }, AudioEncodingType: { ENCODING_TYPE_RAW: 0 },
  SourceType: { SOURCE_TYPE_VOICE_RECOGNITION: 1 },
  createAudioCapturer: async () => new Capturer(),
};
export type audio = any;
