import { LightningElement, api } from 'lwc';

/** Longest a single voice question may run before the mic stops by itself. */
const MAX_LISTEN_MS = 15000;

const ERROR_TEXT = {
    'not-allowed': 'Microphone access is blocked. Allow the microphone for this site in your browser, then try again.',
    'service-not-allowed': 'Microphone access is blocked. Allow the microphone for this site in your browser, then try again.',
    'audio-capture': 'No microphone was found. Connect a microphone and try again.',
    'no-speech': 'No speech was heard. Click the mic and speak again.',
    network: 'Voice search needs an internet connection. Please type your question instead.'
};

/**
 * Qbay voice input (16-12-2026): a mic button that turns speech into text in the browser.
 *
 * Uses the browser's own speech recognition (Chrome, Edge, Safari): free, no API key, no Apex callout.
 * The button is hidden where the browser has no speech recognition (for example Firefox).
 * Based on the voice part of the Qbay-MagicSearch chat prototype (chatbotui), with its fixes:
 * one microphone stream only (no separate waveform stream), the mic is always released, en-IN by default,
 * stops by itself when the speaker stops or after 15 seconds.
 *
 * Events (detail: { text } or { message }):
 *   voiceinterim - words heard so far, while speaking
 *   voiceresult  - the final words, once the speaker stops
 *   voiceerror   - a readable message when the mic cannot be used
 */
export default class QbVoiceInput extends LightningElement {
    /** BCP-47 language of the speaker. */
    @api lang = 'en-IN';
    /** Short label for screen readers and the tooltip. */
    @api label = 'Search by voice';
    @api disabled = false;

    listening = false;
    _recognition;
    _finalText = '';
    _interimText = '';
    _stopTimer;
    _errored = false;

    get supported() {
        return !!(typeof window !== 'undefined' && (window.SpeechRecognition || window.webkitSpeechRecognition));
    }
    get buttonClass() {
        return 'mic' + (this.listening ? ' is-listening' : '');
    }
    get iconName() {
        return this.listening ? 'utility:stop' : 'utility:unmuted';
    }
    get buttonTitle() {
        return this.listening ? 'Stop listening' : this.label;
    }

    handleClick() {
        if (this.listening) {
            this.stop();
        } else {
            this.start();
        }
    }

    /** Enter or Space on the mic must not also run the parent's Enter-to-search. */
    handleKeyUp(event) {
        event.stopPropagation();
    }

    start() {
        if (this.disabled || this.listening || !this.supported) {
            return;
        }
        const Recognition = window.SpeechRecognition || window.webkitSpeechRecognition;
        const rec = new Recognition();
        rec.lang = this.lang || 'en-IN';
        rec.continuous = false;
        rec.interimResults = true;
        rec.maxAlternatives = 1;
        rec.onresult = (event) => this.onResult(event);
        rec.onerror = (event) => this.onError(event);
        rec.onend = () => this.onEnd();

        this._recognition = rec;
        this._finalText = '';
        this._interimText = '';
        this._errored = false;
        try {
            rec.start();
            this.listening = true;
            // eslint-disable-next-line @lwc/lwc/no-async-operation
            this._stopTimer = window.setTimeout(() => this.stop(), MAX_LISTEN_MS);
        } catch (e) {
            this.release();
            this.fire('voiceerror', { message: 'Voice search could not start. Please try again.' });
        }
    }

    @api
    stop() {
        if (this._recognition && this.listening) {
            // stop() keeps what was heard; onend then sends the result
            this._recognition.stop();
        }
    }

    onResult(event) {
        let interim = '';
        for (let i = event.resultIndex; i < event.results.length; i++) {
            const r = event.results[i];
            if (r.isFinal) {
                this._finalText += r[0].transcript;
            } else {
                interim += r[0].transcript;
            }
        }
        this._interimText = interim;
        const text = (this._finalText + ' ' + interim).replace(/\s+/g, ' ').trim();
        if (text) {
            this.fire('voiceinterim', { text });
        }
    }

    onError(event) {
        // 'aborted' is our own stop when the component closes
        if (event.error === 'aborted') {
            return;
        }
        this._errored = true;
        this.fire('voiceerror', { message: ERROR_TEXT[event.error] || 'Voice search stopped. Please try again or type your question.' });
    }

    onEnd() {
        const text = (this._finalText || this._interimText || '').replace(/\s+/g, ' ').trim();
        const errored = this._errored;
        this.release();
        if (text) {
            this.fire('voiceresult', { text });
        } else if (!errored) {
            this.fire('voiceerror', { message: ERROR_TEXT['no-speech'] });
        }
    }

    release() {
        if (this._stopTimer) {
            window.clearTimeout(this._stopTimer);
            this._stopTimer = undefined;
        }
        if (this._recognition) {
            this._recognition.onresult = null;
            this._recognition.onerror = null;
            this._recognition.onend = null;
        }
        this._recognition = undefined;
        this.listening = false;
    }

    fire(name, detail) {
        this.dispatchEvent(new CustomEvent(name, { detail }));
    }

    disconnectedCallback() {
        if (this._recognition) {
            try {
                this._recognition.abort();
            } catch (e) {
                // already stopped
            }
        }
        this.release();
    }
}
