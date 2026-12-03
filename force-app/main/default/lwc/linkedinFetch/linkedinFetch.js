import { LightningElement, api } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import getCard from '@salesforce/apex/LinkedInFetchController.getCard';
import setConsent from '@salesforce/apex/LinkedInFetchController.setConsent';
import saveProfile from '@salesforce/apex/LinkedInFetchController.saveProfile';
import markResult from '@salesforce/apex/LinkedInFetchController.markResult';

// Messages between this card and the Qbay LinkedIn Fetch Chrome extension (sf-bridge.js) on the same page
const FROM_CARD = 'qbay-linkedin-card';
const FROM_EXT = 'qbay-linkedin-ext';
const PING_TIMEOUT_MS = 2000;
const POLL_MS = 4000;
const POLL_MAX = 20;

const STEP_LABELS = {
    opening: 'Opening LinkedIn tab…',
    waiting_for_pick: 'Pick the right person in the LinkedIn tab that opened…',
    reading: 'Reading profile…',
    reading_skills: 'Reading skills…',
    reading_certifications: 'Reading certifications…',
    reading_projects: 'Reading projects…',
    closing: 'Closing LinkedIn tab…'
};

const VERDICT_CLASS = {
    Consistent: 'verdict verdict_ok',
    'LinkedIn stronger': 'verdict verdict_info',
    'Resume overstated': 'verdict verdict_warn',
    Mismatch: 'verdict verdict_bad',
    Unverified: 'verdict'
};

export default class LinkedinFetch extends LightningElement {
    @api recordId;

    card;
    loading = true;
    busy = false;
    progress;
    error;
    extensionReady = false;
    extensionVersion;
    pendingConfirm; // { message, profile }

    _listener;
    _pending = new Map();
    _pollTimer;

    connectedCallback() {
        this._listener = (event) => this.handleMessage(event);
        window.addEventListener('message', this._listener);
        this.load();
        this.ping();
    }

    disconnectedCallback() {
        window.removeEventListener('message', this._listener);
        clearTimeout(this._pollTimer);
    }

    // ------------------------------------------------------------ data

    async load() {
        try {
            this.card = await getCard({ accountId: this.recordId });
            this.error = undefined;
        } catch (e) {
            this.error = this.messageOf(e);
        } finally {
            this.loading = false;
        }
    }

    pollScores(round = 0) {
        clearTimeout(this._pollTimer);
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        this._pollTimer = setTimeout(async () => {
            await this.load();
            if (this.card && this.card.scoringPending && round < POLL_MAX) {
                this.pollScores(round + 1);
            } else {
                this.progress = undefined;
                if (this.card && this.card.scoringPending) {
                    this.toast('Scores still calculating', 'The LinkedIn data is saved. Scores will show when you refresh in a minute.', 'info');
                }
            }
        }, POLL_MS);
    }

    // ------------------------------------------------------------ extension messaging

    newRequestId() {
        return 'r' + Date.now().toString(36) + Math.random().toString(36).slice(2, 10);
    }

    send(type, payload = {}) {
        const requestId = this.newRequestId();
        window.postMessage({ source: FROM_CARD, type, requestId, ...payload }, window.location.origin);
        return requestId;
    }

    ping() {
        const requestId = this.send('PING');
        this._pending.set(requestId, 'PING');
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        setTimeout(() => {
            if (this._pending.has(requestId)) {
                this._pending.delete(requestId);
                this.extensionReady = false;
            }
        }, PING_TIMEOUT_MS);
    }

    handleMessage(event) {
        // same-origin only; requestId must be one this card sent (window identity is not compared because
        // Lightning Web Security wraps window)
        if (event.origin !== window.location.origin) return;
        const data = event.data;
        if (!data || data.source !== FROM_EXT || !this._pending.has(data.requestId)) return;
        const kind = this._pending.get(data.requestId);

        if (kind === 'PING' && data.type === 'PONG') {
            this._pending.delete(data.requestId);
            this.extensionReady = true;
            this.extensionVersion = data.version;
            return;
        }
        if (kind === 'FETCH' && data.type === 'PROGRESS') {
            this.progress = STEP_LABELS[data.step] || data.step;
            return;
        }
        if (kind === 'FETCH' && data.type === 'RESULT') {
            this._pending.delete(data.requestId);
            this.onFetchResult(data);
        }
    }

    // ------------------------------------------------------------ actions

    async handleConsent(event) {
        const value = event.target.checked;
        try {
            await setConsent({ accountId: this.recordId, value });
            this.card = { ...this.card, consent: value };
        } catch (e) {
            this.toast('Consent not saved', this.messageOf(e), 'error');
        }
    }

    handleFetch() {
        this.startFetch('profile', this.card.linkedInUrl);
    }

    handleFind() {
        this.startFetch('search', this.card.searchUrl);
    }

    startFetch(mode, url) {
        if (!this.extensionReady) {
            this.ping();
            this.toast('Extension not found', 'Install or switch on the Qbay LinkedIn Fetch extension in Chrome, then reload this page.', 'warning');
            return;
        }
        this.busy = true;
        this.error = undefined;
        this.pendingConfirm = undefined;
        this.progress = STEP_LABELS.opening;
        const requestId = this.send('FETCH', { mode, url, accountId: this.recordId });
        this._pending.set(requestId, 'FETCH');
    }

    async onFetchResult(data) {
        if (!data.ok) {
            this.busy = false;
            this.progress = undefined;
            const status = data.code === 'NOT_FOUND' ? 'Not found' : data.code === 'FAILED' ? 'Failed' : null;
            if (status) {
                try {
                    await markResult({ accountId: this.recordId, status });
                } catch (e) {
                    // the error below is what matters to the recruiter
                }
            }
            // reload first (it clears old errors), then show this one
            await this.load();
            this.error = data.error || 'LinkedIn could not be read.';
            return;
        }
        await this.save(data.profile, false);
    }

    async save(profile, confirmed) {
        this.busy = true;
        this.progress = 'Saving and scoring…';
        try {
            const res = await saveProfile({ accountId: this.recordId, profileJson: JSON.stringify(profile), confirmed });
            if (res.needsConfirm) {
                this.pendingConfirm = { message: res.message, profile };
                this.progress = undefined;
                return;
            }
            this.toast('LinkedIn saved', res.message, 'success');
            notifyRecordUpdateAvailable([{ recordId: this.recordId }]);
            await this.load();
            if (res.scoring) {
                this.progress = 'Calculating LinkedIn scores…';
                this.pollScores();
            } else {
                this.progress = undefined;
            }
        } catch (e) {
            this.error = this.messageOf(e);
            this.progress = undefined;
        } finally {
            this.busy = false;
        }
    }

    handleConfirmSave() {
        const profile = this.pendingConfirm.profile;
        this.pendingConfirm = undefined;
        this.save(profile, true);
    }

    handleConfirmCancel() {
        this.pendingConfirm = undefined;
    }

    handleRefresh() {
        this.loading = true;
        this.load();
        this.ping();
    }

    // ------------------------------------------------------------ view

    get hasUrl() {
        return this.card && !!this.card.linkedInUrl;
    }

    get fetchLabel() {
        return this.card && this.card.status === 'Captured' ? 'Fetch again' : 'Fetch LinkedIn';
    }

    get blocked() {
        return this.busy || !this.card || !this.card.enabled || !this.card.consent || this.limitReached;
    }

    get limitReached() {
        return this.card && this.card.usedToday >= this.card.dailyLimit;
    }

    get statusLabel() {
        if (!this.card) return '';
        if (this.card.status === 'Captured' && this.card.capturedOn) {
            const d = new Date(this.card.capturedOn);
            const today = new Date();
            return d.toDateString() === today.toDateString() ? 'Captured today' : 'Captured ' + d.toLocaleDateString();
        }
        return this.card.status === 'Not captured' ? 'Unverified' : this.card.status;
    }

    get statusClass() {
        const s = this.card ? this.card.status : '';
        if (s === 'Captured') return 'status status_ok';
        if (s === 'Failed' || s === 'Not found') return 'status status_bad';
        return 'status status_warn';
    }

    get usageText() {
        return this.card ? `${this.card.usedToday} of ${this.card.dailyLimit} fetches used today` : '';
    }

    get capturedText() {
        if (!this.card || !this.card.capturedBy) return '';
        return 'Last fetched by ' + this.card.capturedBy;
    }

    get hasRows() {
        return this.card && this.card.rows && this.card.rows.length > 0;
    }

    get rows() {
        if (!this.hasRows) return [];
        const dash = (v) => (v === null || v === undefined ? '–' : v);
        return this.card.rows.map((r) => {
            const lines = r.reasons ? r.reasons.split('\n').filter((x) => x) : [];
            return {
                ...r,
                jobUrl: '/' + r.jobId,
                resume: dash(r.resumeScore),
                linkedIn: dash(r.linkedInScore),
                verified: dash(r.verifiedScore),
                verdictLabel: r.verdict || (this.card.status === 'Captured' ? 'Scoring…' : 'Unverified'),
                verdictClass: VERDICT_CLASS[r.verdict] || 'verdict',
                hasReasons: lines.length > 0,
                reasonKey: r.matchId + '-reasons',
                reasonLines: lines.map((text, i) => ({ key: r.matchId + '-' + i, text }))
            };
        });
    }

    get loadError() {
        return this.error && !this.card;
    }

    get showInstallHint() {
        return !this.loading && !this.extensionReady;
    }

    // ------------------------------------------------------------ utils

    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }

    messageOf(e) {
        return (e && e.body && e.body.message) || (e && e.message) || 'Something went wrong.';
    }
}
