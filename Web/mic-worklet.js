// Resample a mono stream into fixed 10 ms blocks. Only the worklet's
// message port receives the samples. The audio destination stays silent.
const frames = 240;
class PhoneInput extends AudioWorkletProcessor {
  constructor() {
    super();
    this.block = new Int16Array(frames);
    this.filled = this.phase = this.sum = this.peak = 0;
  }
  process(inputs) {
    const input = inputs[0][0];
    if (!input) return true;
    const ratio = 24000 / sampleRate;
    for (const sample of input) {
      let amount = ratio;
      while (amount > 0) {
        const use = Math.min(1 - this.phase, amount);
        this.sum += use * sample;
        this.phase += use;
        amount -= use;
        if (this.phase >= 1) {
          const value = Math.min(1, Math.max(-1, this.sum));
          this.peak = Math.max(this.peak, Math.abs(value));
          this.block[this.filled++] = Math.round(value * 32767);
          this.phase = this.sum = 0;
          if (this.filled === this.block.length) {
            this.port.postMessage({ pcm: this.block.buffer, peak: this.peak }, [this.block.buffer]);
            this.block = new Int16Array(frames);
            this.filled = this.peak = 0;
          }
        }
      }
    }
    return true;
  }
}
registerProcessor("aircontrol-input", PhoneInput);
