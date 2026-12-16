import { LightningElement, api } from 'lwc';
import { NavigationMixin } from 'lightning/navigation';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getFeed from '@salesforce/apex/CmChatterController.getFeed';
import addComment from '@salesforce/apex/CmChatterController.addComment';
import toggleLike from '@salesforce/apex/CmChatterController.toggleLike';
import toggleFollow from '@salesforce/apex/CmChatterController.toggleFollow';
import postWithFiles from '@salesforce/apex/CmChatterController.postWithFiles';
import postPoll from '@salesforce/apex/CmChatterController.postPoll';
import votePoll from '@salesforce/apex/CmChatterController.votePoll';
import postFeed from '@salesforce/apex/CmWorkspaceController.postFeed';

const MAX_CHOICES = 10;

function errorText(e) {
    if (!e) return 'Unknown error';
    if (e.body && e.body.message) return e.body.message;
    return e.message || String(e);
}
function fmtWhen(v) {
    if (!v) return '';
    return new Date(v).toLocaleString('en-IN', { day: '2-digit', month: 'short', year: 'numeric', hour: '2-digit', minute: '2-digit' });
}

/**
 * Part 1 (10-12-2026): Chatter of one record inside the Candidate Matching drawer, close to the standard feed:
 * post, comment, like / unlike, follow / unfollow. Loads when the Chatter tab is opened (lazy), and again after
 * each change.
 * Part 1b (10-12-2026): the publisher has Post / File / Poll, like the standard one: attach files to a post
 * (they open in the standard file preview) and create a poll; everyone can vote and see the counts.
 */
/** CM-MSG-5: the detail line of each success toast */
const DONE_TEXT = {
    Posted: "Your post is on this record's Chatter feed.",
    'Posted with files': "Your post and its files are on this record's Chatter feed.",
    'Poll posted': "Your poll is on this record's Chatter feed.",
    'Comment added': 'Your comment was added to the post.',
    'Vote saved': 'Your vote was counted.'
};

export default class CmChatterFeed extends NavigationMixin(LightningElement) {
    @api
    get recordId() {
        return this._id;
    }
    set recordId(v) {
        if (v !== this._id) {
            this._id = v;
            this.resetComposer();
            if (this._connected) this.load();
        }
    }
    _id;
    _connected = false;

    feed;
    loading = false;
    busy = false;
    mode = 'post';
    postText = '';
    files = [];
    question = '';
    choices = ['', ''];
    replyFor;
    replyText = '';

    connectedCallback() {
        this._connected = true;
        this.load();
    }
    disconnectedCallback() {
        this._connected = false;
    }

    async load() {
        const id = this._id;
        if (!id) return;
        this.loading = true;
        try {
            const f = await getFeed({ recordId: id });
            if (id === this._id) this.feed = f;
        } catch (e) {
            this.toast('Could not load Chatter', errorText(e), 'error');
        } finally {
            this.loading = false;
        }
    }
    resetComposer() {
        this.postText = '';
        this.files = [];
        this.question = '';
        this.choices = ['', ''];
    }

    // ------------------------------------------------------------------ composer: Post / File / Poll

    get modeItems() {
        return [
            { key: 'post', label: 'Post' },
            { key: 'file', label: 'File' },
            { key: 'poll', label: 'Poll' }
        ].map((m) => ({ ...m, cls: m.key === this.mode ? 'is-on' : '' }));
    }
    handleMode(event) {
        this.mode = event.currentTarget.dataset.key;
    }
    get isPostMode() {
        return this.mode === 'post';
    }
    get isFileMode() {
        return this.mode === 'file';
    }
    get isPollMode() {
        return this.mode === 'poll';
    }
    get postDisabled() {
        return this.busy || !(this.postText || '').trim();
    }
    get filePostDisabled() {
        return this.busy || this.files.length === 0;
    }
    get hasFiles() {
        return this.files.length > 0;
    }
    get choiceRows() {
        return this.choices.map((v, i) => ({ key: 'c' + i, index: i, value: v, label: 'Choice ' + (i + 1) }));
    }
    get canAddChoice() {
        return this.choices.length < MAX_CHOICES;
    }
    get pollDisabled() {
        return this.busy || !(this.question || '').trim() || this.choices.filter((c) => (c || '').trim()).length < 2;
    }
    handlePostText(event) {
        this.postText = event.target.value;
    }
    handleQuestion(event) {
        this.question = event.target.value;
    }
    handleChoice(event) {
        const i = Number(event.target.dataset.index);
        const next = [...this.choices];
        next[i] = event.target.value;
        this.choices = next;
    }
    addChoice() {
        if (this.canAddChoice) this.choices = [...this.choices, ''];
    }
    handleUploaded(event) {
        const up = (event.detail.files || []).map((f) => ({ documentId: f.documentId, name: f.name }));
        this.files = [...this.files, ...up];
    }
    removeFile(event) {
        const id = event.currentTarget.dataset.id;
        this.files = this.files.filter((f) => f.documentId !== id);
    }

    async handlePost() {
        const ok = await this.run(() => postFeed({ parentId: this._id, text: this.postText.trim(), mentionUserId: null }), 'Posted');
        if (ok) this.postText = '';
    }
    async handleFilePost() {
        const ids = this.files.map((f) => f.documentId);
        const ok = await this.run(() => postWithFiles({ recordId: this._id, text: (this.postText || '').trim(), documentIds: ids }), 'Posted with files');
        if (ok) {
            this.postText = '';
            this.files = [];
        }
    }
    async handlePoll() {
        const choices = this.choices.map((c) => (c || '').trim()).filter(Boolean);
        const ok = await this.run(() => postPoll({ recordId: this._id, question: this.question.trim(), choices }), 'Poll posted');
        if (ok) {
            this.question = '';
            this.choices = ['', ''];
        }
    }

    // ------------------------------------------------------------------ feed

    get canPost() {
        return !!(this.feed && this.feed.canPost);
    }
    get followLabel() {
        return this.feed && this.feed.following ? 'Following ✓' : 'Follow';
    }
    get followTitle() {
        return this.feed && this.feed.following ? 'Stop following this record' : 'Get its updates in your Chatter feed';
    }
    get posts() {
        if (!this.feed) return [];
        return this.feed.posts.map((p) => ({
            ...p,
            when: fmtWhen(p.whenOn),
            likeLabel: p.likedByMe ? 'Liked' : 'Like',
            likeCls: 'cm-cf-link' + (p.likedByMe ? ' is-on' : ''),
            likeText: p.likeCount ? p.likeCount + (p.likeCount === 1 ? ' like' : ' likes') : '',
            commentText: p.comments.length ? p.comments.length + (p.comments.length === 1 ? ' comment' : ' comments') : 'Comment',
            hasComments: p.comments.length > 0,
            comments: p.comments.map((c) => ({ ...c, when: fmtWhen(c.whenOn) })),
            hasBody: !!p.body,
            hasFiles: !!(p.files && p.files.length),
            files: (p.files || []).map((f) => ({ ...f, label: f.title + (f.ext ? '.' + f.ext : '') })),
            poll: p.poll ? this.pollView(p.poll) : null,
            replying: this.replyFor === p.id
        }));
    }
    pollView(poll) {
        const total = poll.totalVotes || 0;
        return {
            totalText: total + (total === 1 ? ' vote' : ' votes'),
            choices: poll.choices.map((c) => {
                const pct = total ? Math.round((c.votes * 100) / total) : 0;
                const mine = c.id === poll.myChoiceId;
                return {
                    ...c,
                    mine,
                    pctText: c.votes + ' · ' + pct + '%',
                    barStyle: 'width:' + pct + '%',
                    cls: 'cm-cf-choice' + (mine ? ' is-on' : ''),
                    title: mine ? 'Your vote' : 'Vote for this'
                };
            })
        };
    }
    get noPosts() {
        return !this.loading && this.posts.length === 0;
    }
    handleReplyText(event) {
        this.replyText = event.target.value;
    }
    get replyDisabled() {
        return this.busy || !(this.replyText || '').trim();
    }
    openReply(event) {
        const id = event.currentTarget.dataset.id;
        this.replyFor = this.replyFor === id ? undefined : id;
        this.replyText = '';
    }
    async handleReply(event) {
        const id = event.currentTarget.dataset.id;
        const ok = await this.run(() => addComment({ feedItemId: id, text: this.replyText.trim() }), 'Comment added');
        if (ok) {
            this.replyFor = undefined;
            this.replyText = '';
        }
    }
    handleLike(event) {
        const id = event.currentTarget.dataset.id;
        return this.run(() => toggleLike({ feedItemId: id }));
    }
    handleVote(event) {
        const postId = event.currentTarget.dataset.post;
        const choiceId = event.currentTarget.dataset.id;
        return this.run(() => votePoll({ feedItemId: postId, choiceId }), 'Vote saved');
    }
    handleFollow() {
        return this.run(() => toggleFollow({ recordId: this._id }));
    }
    openFile(event) {
        this[NavigationMixin.Navigate]({
            type: 'standard__namedPage',
            attributes: { pageName: 'filePreview' },
            state: { selectedRecordId: event.currentTarget.dataset.id }
        });
    }

    /** runs one change, then reloads the feed; returns true when it worked */
    async run(action, doneTitle) {
        this.busy = true;
        try {
            await action();
            // CM-MSG-5 (15-12-2026): every success toast says what happened
            if (doneTitle) this.toast(doneTitle, DONE_TEXT[doneTitle] || '', 'success');
            await this.load();
            return true;
        } catch (e) {
            this.toast('Could not save', errorText(e), 'error');
            return false;
        } finally {
            this.busy = false;
        }
    }
    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
}