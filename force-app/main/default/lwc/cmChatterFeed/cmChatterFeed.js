import { LightningElement, api } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getFeed from '@salesforce/apex/CmChatterController.getFeed';
import addComment from '@salesforce/apex/CmChatterController.addComment';
import toggleLike from '@salesforce/apex/CmChatterController.toggleLike';
import toggleFollow from '@salesforce/apex/CmChatterController.toggleFollow';
import postFeed from '@salesforce/apex/CmWorkspaceController.postFeed';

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
 */
export default class CmChatterFeed extends LightningElement {
    @api
    get recordId() {
        return this._id;
    }
    set recordId(v) {
        if (v !== this._id) {
            this._id = v;
            if (this._connected) this.load();
        }
    }
    _id;
    _connected = false;

    feed;
    loading = false;
    postText = '';
    busy = false;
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
            replying: this.replyFor === p.id
        }));
    }
    get noPosts() {
        return !this.loading && this.posts.length === 0;
    }
    get postDisabled() {
        return this.busy || !(this.postText || '').trim();
    }
    get replyDisabled() {
        return this.busy || !(this.replyText || '').trim();
    }
    handlePostText(event) {
        this.postText = event.target.value;
    }
    handleReplyText(event) {
        this.replyText = event.target.value;
    }
    openReply(event) {
        const id = event.currentTarget.dataset.id;
        this.replyFor = this.replyFor === id ? undefined : id;
        this.replyText = '';
    }

    async handlePost() {
        await this.run(() => postFeed({ parentId: this._id, text: this.postText.trim(), mentionUserId: null }), 'Posted');
        this.postText = '';
    }
    async handleReply(event) {
        const id = event.currentTarget.dataset.id;
        await this.run(() => addComment({ feedItemId: id, text: this.replyText.trim() }), 'Comment added');
        this.replyFor = undefined;
        this.replyText = '';
    }
    handleLike(event) {
        const id = event.currentTarget.dataset.id;
        return this.run(() => toggleLike({ feedItemId: id }));
    }
    handleFollow() {
        return this.run(() => toggleFollow({ recordId: this._id }));
    }
    async run(action, doneTitle) {
        this.busy = true;
        try {
            await action();
            if (doneTitle) this.toast(doneTitle, '', 'success');
            await this.load();
        } catch (e) {
            this.toast('Could not save', errorText(e), 'error');
        } finally {
            this.busy = false;
        }
    }
    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }
}
