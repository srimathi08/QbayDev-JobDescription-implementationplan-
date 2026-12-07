import { LightningElement, api } from 'lwc';
import { NavigationMixin } from 'lightning/navigation';
import getCandidate360 from '@salesforce/apex/CandidateMatchingController.getCandidate360';

const STRONG = 70;
const ELIGIBLE = 50;

function errorText(e) {
    if (!e) return 'Unknown error';
    if (e.body && e.body.message) return e.body.message;
    return e.message || String(e);
}
function num(v) {
    return v === null || v === undefined ? '—' : String(Math.round(v));
}
function ringStyle(v) {
    const p = Math.max(0, Math.min(100, Math.round(v || 0)));
    const c = v >= STRONG ? 'var(--cm-teal-500)' : v >= ELIGIBLE ? 'var(--cm-amber)' : 'var(--cm-line-strong)';
    return 'background: conic-gradient(' + c + ' ' + p + '%, var(--cm-line) 0);';
}
function verdictCls(v) {
    if (!v) return 'cm-pill';
    if (v === 'Consistent' || v === 'LinkedIn stronger') return 'cm-pill tone-good';
    if (v === 'Resume overstated') return 'cm-pill tone-wait';
    if (v === 'Mismatch') return 'cm-pill tone-bad';
    return 'cm-pill';
}
function statusCls(s) {
    if (!s) return 'cm-pill';
    if (['Selected', 'Joined', 'Client Interview Scheduled', 'Client Interview Completed', 'Completed'].includes(s)) return 'cm-pill tone-good';
    if (['Presented', 'Scheduled', 'Rescheduled'].includes(s)) return 'cm-pill tone-wait';
    if (['Rejected', 'Withdrawn', 'Screening Rejected', 'No Show', 'Cancelled'].includes(s)) return 'cm-pill tone-bad';
    return 'cm-pill';
}
function withKeys(list, prefix) {
    return (list || []).map((x, i) => ({ ...x, key: x.key || prefix + i }));
}

/**
 * Candidate 360 (03-12-2026): one popup with every detail of a candidate in cards - job fit with scores,
 * about, experience, education, skills, certifications, projects, client lineups, interviews, files and activity.
 * Events: close, openjob {jobId, tab}, fetch {candidateId}.
 */
export default class CandidateMatching360 extends NavigationMixin(LightningElement) {
    _candidateId;
    @api fromJob; // CM-360: name of the job this 360 was opened from ("Back to ...")
    data;
    error;
    loading = false;

    @api
    get candidateId() {
        return this._candidateId;
    }
    set candidateId(v) {
        if (v === this._candidateId) return;
        this._candidateId = v;
        this.fitAll = false;
        this.load();
    }

    @api
    reload() {
        return this.load();
    }

    async load() {
        const id = this._candidateId;
        if (!id) return;
        this.loading = true;
        this.error = undefined;
        try {
            const d = await getCandidate360({ candidateId: id });
            if (id !== this._candidateId) return;
            this.data = d;
        } catch (e) {
            this.error = errorText(e);
        } finally {
            this.loading = false;
        }
    }

    connectedCallback() {
        this._esc = (e) => {
            if (e.key === 'Escape') this.close();
        };
        window.addEventListener('keydown', this._esc);
    }
    disconnectedCallback() {
        window.removeEventListener('keydown', this._esc);
    }

    // ------------------------------------------------------------------ header

    get ready() {
        return !!this.data && !this.loading;
    }
    get d() {
        return this.data || {};
    }
    get facts() {
        const d = this.d;
        const out = [];
        if (d.experience) out.push({ key: 'x', icon: 'utility:clock', text: d.experience });
        if (d.location) out.push({ key: 'l', icon: 'utility:location', text: d.location });
        if (d.preferredLocation && d.preferredLocation !== d.location) out.push({ key: 'p', icon: 'utility:checkin', text: 'Prefers ' + d.preferredLocation });
        if (d.notice) out.push({ key: 'n', icon: 'utility:date_time', text: 'Notice ' + d.notice });
        if (d.status) out.push({ key: 's', icon: 'utility:record', text: d.status });
        return out;
    }
    get roleLine() {
        const d = this.d;
        if (d.designation && d.organization) return d.designation + ' at ' + d.organization;
        return d.designation || d.organization || '';
    }
    get bestText() {
        return num(this.d.bestScore);
    }
    get bestRing() {
        return ringStyle(this.d.bestScore);
    }
    get hasBest() {
        return this.d.bestScore !== null && this.d.bestScore !== undefined;
    }
    get linkedInLine() {
        const d = this.d;
        if (d.linkedInOn) return 'LinkedIn checked ' + new Date(d.linkedInOn).toLocaleDateString('en-IN', { day: '2-digit', month: 'short', year: 'numeric' });
        return d.linkedIn ? 'LinkedIn not fetched yet' : 'No LinkedIn link';
    }
    get kpis() {
        const d = this.d;
        const open = (d.matches || []).filter((m) => m.openJob && m.finalScore >= ELIGIBLE).length;
        return [
            { key: 'a', label: 'Open jobs at 50+', value: open, target: 'fit' },
            { key: 'b', label: 'Skills', value: (d.skills || []).length, target: 'skills' },
            { key: 'c', label: 'Certifications', value: (d.certifications || []).length, target: 'certs' },
            { key: 'd', label: 'Projects', value: (d.projects || []).length, target: 'projects' },
            { key: 'e', label: 'Presented', value: (d.presented || []).length, target: 'presented' },
            { key: 'f', label: 'Interviews', value: (d.interviews || []).length, target: 'interviews' }
        ];
    }
    goCard(event) {
        const target = event.currentTarget.dataset.target;
        if (target === 'fit') this.fitAll = false;
        const el = this.template.querySelector('[data-card="' + target + '"]');
        if (!el) return;
        el.scrollIntoView({ behavior: 'smooth', block: 'start' });
        el.classList.add('is-flash');
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        setTimeout(() => el.classList.remove('is-flash'), 1200);
    }

    // ------------------------------------------------------------------ job fit: good fits first

    fitAll = false;
    get fitSource() {
        const all = this.d.matches || [];
        if (this.fitAll) return all;
        return all.filter((m) => m.openJob && m.finalScore !== null && m.finalScore !== undefined && m.finalScore >= ELIGIBLE);
    }
    get fitHidden() {
        return (this.d.matches || []).length - this.fitSource.length;
    }
    get fitToggleLabel() {
        if (this.fitAll) return 'Good fits only';
        return this.fitHidden ? 'Show all ' + (this.d.matches || []).length : '';
    }
    get fitTitleNote() {
        return this.fitAll ? 'every job scored, including closed jobs and low scores' : 'open jobs where the score is 50 or more';
    }
    toggleFit() {
        this.fitAll = !this.fitAll;
    }
    get fitEmpty() {
        if (!(this.d.matches || []).length) return 'Not matched to any job yet.';
        return 'No open job scores 50 or more for this person. ' + this.fitHidden + ' lower or closed matches are hidden.';
    }

    // ------------------------------------------------------------------ cards

    get matchRows() {
        return this.fitSource.map((m) => ({
            ...m,
            key: m.id,
            ring: ringStyle(m.finalScore),
            finalText: num(m.finalScore),
            resumeText: num(m.resumeScore),
            liText: num(m.linkedInScore),
            meta: [m.client, m.stage, m.openJob ? null : 'closed'].filter(Boolean).join(' · '),
            verdictCls: verdictCls(m.verdict),
            verdictText: m.verdict || 'LinkedIn not checked',
            matchedTags: (m.matched || []).map((t, i) => ({ key: m.id + 'm' + i, t })),
            missingTags: (m.missing || []).map((t, i) => ({ key: m.id + 'x' + i, t })),
            hasMatched: (m.matched || []).length > 0,
            hasMissing: (m.missing || []).length > 0
        }));
    }
    get hasMatches() {
        return this.matchRows.length > 0;
    }
    get experience() {
        return withKeys(this.d.experienceLines, 'e').map((l) => ({ ...l, dotCls: 'cm360-dot' + (l.status === 'current' ? ' is-now' : ''), isLinkedIn: l.status === 'linkedin' }));
    }
    get hasExperience() {
        return this.experience.length > 0;
    }
    get education() {
        return withKeys(this.d.education, 'ed');
    }
    get hasEducation() {
        return this.education.length > 0;
    }
    get skills() {
        const list = (this.d.skills || []).slice().sort((a, b) => (b.primary === true) - (a.primary === true));
        return list.map((s, i) => ({
            key: 's' + i,
            name: s.name,
            detail: [s.level, s.years ? s.years + (String(s.years).match(/[a-z]/i) ? '' : ' yrs') : null].filter(Boolean).join(' · '),
            cls: 'cm360-skill' + (s.primary ? ' is-primary' : ''),
            certified: s.certified
        }));
    }
    get hasSkills() {
        return this.skills.length > 0;
    }
    get liSkills() {
        return (this.d.linkedInSkills || []).map((t, i) => ({ key: 'li' + i, t }));
    }
    get hasLiSkills() {
        return this.liSkills.length > 0;
    }
    get certifications() {
        return withKeys(this.d.certifications, 'c').map((c) => ({ ...c, cls: statusCls(c.status) }));
    }
    get hasCerts() {
        return this.certifications.length > 0;
    }
    get projects() {
        return withKeys(this.d.projects, 'p').map((p) => ({ ...p, tagList: (p.tags || []).map((t, i) => ({ key: p.key + 't' + i, t })), hasTags: (p.tags || []).length > 0 }));
    }
    get hasProjects() {
        return this.projects.length > 0;
    }
    get presented() {
        return withKeys(this.d.presented, 'pr').map((p) => ({ ...p, cls: statusCls(p.status) }));
    }
    get hasPresented() {
        return this.presented.length > 0;
    }
    get interviews() {
        return withKeys(this.d.interviews, 'iv').map((p) => ({ ...p, cls: statusCls(p.status) }));
    }
    get hasInterviews() {
        return this.interviews.length > 0;
    }
    get files() {
        return withKeys(this.d.files, 'f');
    }
    get hasFiles() {
        return this.files.length > 0;
    }
    get activity() {
        return withKeys(this.d.activity, 'a');
    }
    get hasActivity() {
        return this.activity.length > 0;
    }
    get hasAbout() {
        const d = this.d;
        return !!(d.headline || d.about || d.languages);
    }
    get counts() {
        const d = this.d;
        return {
            matches: this.fitSource.length,
            exp: (d.experienceLines || []).filter((l) => l.status !== 'linkedin').length,
            skills: (d.skills || []).length,
            certs: (d.certifications || []).length,
            projects: (d.projects || []).length,
            presented: (d.presented || []).length,
            interviews: (d.interviews || []).length,
            files: (d.files || []).length,
            activity: (d.activity || []).length
        };
    }

    // ------------------------------------------------------------------ actions

    close() {
        this.dispatchEvent(new CustomEvent('close'));
    }
    stop(event) {
        event.stopPropagation();
    }
    openRecord() {
        this.navTo(this._candidateId);
    }
    fetchLinkedIn() {
        this.dispatchEvent(new CustomEvent('fetch', { detail: { candidateId: this._candidateId } }));
    }
    openJob(event) {
        const jobId = event.currentTarget.dataset.job;
        const tab = event.currentTarget.dataset.tab || 'j360';
        const jobName = event.currentTarget.dataset.name;
        if (jobId) this.dispatchEvent(new CustomEvent('openjob', { detail: { jobId, tab, jobName, candidateName: this.d.name } }));
    }
    openItem(event) {
        this.navTo(event.currentTarget.dataset.id);
    }
    openFile(event) {
        const id = event.currentTarget.dataset.id;
        this[NavigationMixin.Navigate]({ type: 'standard__namedPage', attributes: { pageName: 'filePreview' }, state: { selectedRecordId: id } });
    }
    get mailHref() {
        return this.d.email ? 'mailto:' + this.d.email : null;
    }
    get telHref() {
        return this.d.phone ? 'tel:' + this.d.phone : null;
    }
    navTo(recordId) {
        if (!recordId) return;
        this[NavigationMixin.Navigate]({ type: 'standard__recordPage', attributes: { recordId, actionName: 'view' } });
    }
}