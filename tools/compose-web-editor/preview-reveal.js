// Presentation only: every displayed grapheme comes from the latest recognized
// partial. Recognition and persistence never wait for this controller.
export class PreviewReveal {
    constructor({ emit, now = () => performance.now(), request = cb => requestAnimationFrame(cb),
                  cancel = id => cancelAnimationFrame(id), reduced = () => false, duration = 120,
                  hold = 0, speed = 90 }) {
        // hold > 0 switches to burst mode: wait until `hold` words are heard and
        // not shown, then type them out at `speed` graphemes a second.
        Object.assign(this, { emit, now, request, cancel, reduced, duration, hold, speed });
        this.typing = false;
        this.last = 0;
        this.carry = 0;
        this.visible = "";
        this.target = null;
        this.frame = null;
        this.deadline = null;
        this.immediate = false;
        this.segmenter = typeof Intl.Segmenter === "function" ? new Intl.Segmenter(undefined, { granularity: "grapheme" }) : null;
    }
    characters(text) {
        return this.segmenter ? Array.from(this.segmenter.segment(text), part => part.segment) : Array.from(text);
    }
    stopFrame() {
        if (this.frame !== null) this.cancel(this.frame);
        this.frame = null;
        this.typing = false;
    }
    words(text) { return text.split(/\s+/).filter(Boolean).length; }
    setBurst(next) {
        const current = this.characters(this.visible), target = this.characters(next);
        let shared = 0;
        while (shared < current.length && shared < target.length && current[shared] === target[shared]) shared++;
        if (shared < current.length) { this.visible = target.slice(0, shared).join(""); this.emit(this.visible, this.typing); }
        if (this.visible === next) { if (this.typing) { this.stopFrame(); this.emit(this.visible, false); } return; }
        if (this.typing) return; // The running burst reads the latest target each frame.
        if (this.words(next.slice(this.visible.length)) < this.hold) return;
        this.typing = true; this.carry = 1; this.last = this.now();
        const tick = () => {
            this.frame = null;
            if (this.reduced()) { this.flush(); return; }
            const at = this.now(), all = this.characters(this.target ?? "");
            this.carry += (at - this.last) / 1000 * this.speed; this.last = at;
            const shown = this.characters(this.visible).length;
            const count = Math.min(all.length, shown + Math.floor(this.carry));
            this.carry -= count - shown;
            this.visible = all.slice(0, count).join("");
            if (count >= all.length) { this.typing = false; this.emit(this.visible, false); return; }
            this.emit(this.visible, true);
            this.frame = this.request(tick);
        };
        this.emit(this.visible, true);
        this.frame = this.request(tick);
    }
    set(value) {
        if (value == null) {
            this.stopFrame(); this.target = null; this.visible = "";
            this.deadline = null; this.immediate = false; this.emit(null);
            return;
        }
        const next = String(value);
        if (this.hold > 0 && !this.reduced() && !this.immediate && next) {
            // The caret and margin bar show from the first partial, before any burst.
            if (this.target === null) this.emit(this.visible, false);
            this.target = next; this.setBurst(next); return;
        }
        if (this.target === next && this.frame !== null) return;
        const oldDeadline = this.deadline;
        this.stopFrame();
        this.target = next;
        if (this.reduced() || this.immediate || !next) { this.flush(); return; }
        const current = this.characters(this.visible), target = this.characters(next);
        let shared = 0;
        while (shared < current.length && shared < target.length && current[shared] === target[shared]) shared++;
        // Apply corrections/removals immediately; never finish animating stale text.
        this.visible = target.slice(0, shared).join("");
        this.emit(this.visible);
        if (this.visible === next) { this.deadline = null; return; }
        const started = this.now();
        // Superseding updates cannot indefinitely postpone already pending text.
        this.deadline = oldDeadline === null ? started + this.duration : Math.min(oldDeadline, started + this.duration);
        const deadline = this.deadline, remaining = Math.max(0, deadline - started);
        const tick = () => {
            this.frame = null;
            if (this.reduced() || this.now() >= deadline || !remaining) { this.flush(); return; }
            const fraction = Math.min(1, Math.max(0, (this.now() - started) / remaining));
            const count = shared + Math.ceil((target.length - shared) * fraction);
            this.visible = target.slice(0, count).join("");
            this.emit(this.visible);
            this.frame = this.request(tick);
        };
        this.frame = this.request(tick);
    }
    flush() {
        this.stopFrame(); this.deadline = null;
        if (this.target !== null) { this.visible = this.target; this.emit(this.visible, false); }
    }
    finish() { this.immediate = true; this.flush(); }
    dispose() { this.set(null); }
}
