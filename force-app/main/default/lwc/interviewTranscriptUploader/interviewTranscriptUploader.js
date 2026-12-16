import { LightningElement, api, track } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import transcribeAudioChunk from '@salesforce/apex/InterviewTranscriptService.transcribeAudioChunk';
import processTranscriptAndAutoSave from '@salesforce/apex/InterviewTranscriptService.processTranscriptAndAutoSave';

const TARGET_SAMPLE_RATE = 16000;
const CHUNK_SECONDS = 60;
const OVERLAP_SECONDS = 5;

export default class InterviewTranscriptUploader extends LightningElement {
    @api opportunityId;
    @api candidateId;

    @track interviewDate;
    @track isBusy = false;
    @track statusMessage = '';
    @track errorMessage = '';
    @track lastSaved;

    handleCandidateChange(e) {
        this.candidateId = e.detail.value && e.detail.value[0] ? e.detail.value[0] : null;
    }

    handleOpportunityChange(e) {
        this.opportunityId = e.detail.value && e.detail.value[0] ? e.detail.value[0] : null;
    }

    handleDateChange(e) {
        this.interviewDate = e.target.value || null;
    }

    async handleFileSelected(event) {
        const file = event.target.files && event.target.files[0];
        event.target.value = '';
        if (!file) return;

        this.errorMessage = '';
        this.lastSaved = null;
        this.isBusy = true;

        try {
            const lower = file.name.toLowerCase();
            let rawTranscript = '';

            if (lower.endsWith('.vtt') || lower.endsWith('.srt') || lower.endsWith('.txt')) {
                this.statusMessage = `Reading transcript "${file.name}"...`;
                rawTranscript = await file.text();
            } else {
                rawTranscript = await this.extractAndTranscribeRecording(file);
            }

            if (!rawTranscript || !rawTranscript.trim()) {
                throw new Error('No speech or text could be read from this file.');
            }

            this.statusMessage = 'Extracting technical questions and auto-saving to Salesforce...';
            const result = await processTranscriptAndAutoSave({
                rawTranscript,
                fileName: file.name,
                candidateIdOverride: this.candidateId || null,
                opportunityIdOverride: this.opportunityId || null,
                interviewDateOverride: this.interviewDate || null
            });

            this.lastSaved = result;
            this.toast(
                'Interview Questions Saved',
                `Auto-saved ${result.questionCount} technical question(s) to Submitted Interview Questions.`,
                'success'
            );
            this.dispatchEvent(new CustomEvent('saved', { detail: result }));
        } catch (err) {
            this.errorMessage = this.extractError(err);
            this.toast('Transcript Error', this.errorMessage, 'error');
        } finally {
            this.isBusy = false;
            this.statusMessage = '';
        }
    }

    async extractAndTranscribeRecording(file) {
        this.statusMessage = `Extracting audio from "${file.name}" in browser...`;
        const arrayBuf = await file.arrayBuffer();
        const AudioCtx = window.AudioContext || window.webkitAudioContext;
        if (!AudioCtx) {
            throw new Error('This browser does not support Web Audio decoding. Please upload a .vtt or .txt transcript.');
        }

        const audioCtx = new AudioCtx();
        let decoded;
        try {
            decoded = await audioCtx.decodeAudioData(arrayBuf.slice(0));
        } finally {
            if (audioCtx.close) await audioCtx.close();
        }

        const totalFrames = Math.ceil(decoded.duration * TARGET_SAMPLE_RATE);
        const offline = new OfflineAudioContext(1, totalFrames, TARGET_SAMPLE_RATE);
        const src = offline.createBufferSource();
        src.buffer = decoded;
        src.connect(offline.destination);
        src.start(0);
        const rendered = await offline.startRendering();
        const samples = rendered.getChannelData(0);

        const chunkSamples = TARGET_SAMPLE_RATE * CHUNK_SECONDS;
        const stepSamples = TARGET_SAMPLE_RATE * (CHUNK_SECONDS - OVERLAP_SECONDS);
        const totalChunks = samples.length <= chunkSamples
            ? 1
            : 1 + Math.ceil((samples.length - chunkSamples) / stepSamples);
        const textParts = [];

        for (let idx = 0; idx < totalChunks; idx++) {
            this.statusMessage = `Transcribing audio (${idx + 1} of ${totalChunks})...`;
            const start = idx * stepSamples;
            const end = Math.min(samples.length, start + chunkSamples);
            const slice = samples.subarray(start, end);
            const wavBase64 = this.encodeWavBase64(slice, TARGET_SAMPLE_RATE);
            const chunkText = await transcribeAudioChunk({
                base64Wav: wavBase64,
                fileName: `${file.name}_part${idx + 1}.wav`
            });
            if (chunkText && chunkText.trim()) {
                textParts.push(chunkText.trim());
            }
            if (end >= samples.length) break;
        }
        return textParts.join('\n');
    }

    encodeWavBase64(float32Samples, sampleRate) {
        const buffer = new ArrayBuffer(44 + float32Samples.length * 2);
        const view = new DataView(buffer);

        const writeStr = (offset, str) => {
            for (let i = 0; i < str.length; i++) view.setUint8(offset + i, str.charCodeAt(i));
        };
        writeStr(0, 'RIFF');
        view.setUint32(4, 36 + float32Samples.length * 2, true);
        writeStr(8, 'WAVE');
        writeStr(12, 'fmt ');
        view.setUint32(16, 16, true);
        view.setUint16(20, 1, true);
        view.setUint16(22, 1, true);
        view.setUint32(24, sampleRate, true);
        view.setUint32(28, sampleRate * 2, true);
        view.setUint16(32, 2, true);
        view.setUint16(34, 16, true);
        writeStr(36, 'data');
        view.setUint32(40, float32Samples.length * 2, true);

        let offset = 44;
        for (let i = 0; i < float32Samples.length; i++, offset += 2) {
            const s = Math.max(-1, Math.min(1, float32Samples[i]));
            view.setInt16(offset, s < 0 ? s * 0x8000 : s * 0x7fff, true);
        }

        const bytes = new Uint8Array(buffer);
        let binary = '';
        const step = 0x8000;
        for (let i = 0; i < bytes.length; i += step) {
            binary += String.fromCharCode.apply(null, bytes.subarray(i, i + step));
        }
        return btoa(binary);
    }

    extractError(err) {
        if (!err) return 'Unknown error';
        if (err.body && err.body.message) return err.body.message;
        if (err.message) return err.message;
        return JSON.stringify(err);
    }

    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
}