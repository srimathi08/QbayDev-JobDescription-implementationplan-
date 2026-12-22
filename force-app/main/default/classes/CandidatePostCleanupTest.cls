@IsTest
private class CandidatePostCleanupTest {

    @IsTest
    static void gmailQuoteSpanningLinesIsRemoved() {
        String body = '[Candidate reply] Subject: Re: [QB-0001] Opportunity\nMessage: replying to this mail, "im interested"\n\n'
            + 'On Thu, Dec 17, 2026 at 4:23 PM Anantha Vignesh <\nemail@00de1000001y01weac.sfcustomeremail.com>\nwrote:\n\n> Dear ZZ,\n> We came across your profile';
        String out = CandidateReplyChatterPoster.stripQuotedText(body);
        System.assertEquals('[Candidate reply] Subject: Re: [QB-0001] Opportunity\nMessage: replying to this mail, "im interested"', out);
    }

    @IsTest
    static void outlookAndArrowQuotesAreRemoved() {
        String outlook = '[Candidate reply] Subject: RE: Interview\nMessage: Monday works.\n\nFrom: Recruiter <r@x.com>\nSent: Monday\nTo: me\nSubject: Interview';
        System.assertEquals('[Candidate reply] Subject: RE: Interview\nMessage: Monday works.', CandidateReplyChatterPoster.stripQuotedText(outlook));
        String arrows = '[Candidate reply] Subject: Re: x\nMessage: Yes.\n> old line';
        System.assertEquals('[Candidate reply] Subject: Re: x\nMessage: Yes.', CandidateReplyChatterPoster.stripQuotedText(arrows));
        String original = '[Candidate reply] Subject: x\nMessage: Ok\n-----Original Message-----\nold';
        System.assertEquals('[Candidate reply] Subject: x\nMessage: Ok', CandidateReplyChatterPoster.stripQuotedText(original));
    }

    @IsTest
    static void normalTextIsKept() {
        String plain = '[Candidate reply] Subject: Hi\nMessage: On Monday I can join.\nFrom: next week I am free.';
        System.assertEquals(plain, CandidateReplyChatterPoster.stripQuotedText(plain));
        String headerFrom = '[Unverified reply] From: a@b.com | Subject: x\nMessage: hello';
        System.assertEquals(headerFrom, CandidateReplyChatterPoster.stripQuotedText(headerFrom));
        System.assertEquals(null, CandidateReplyChatterPoster.stripQuotedText(null));
    }

    static Account candidate(String email) {
        Account a = new Account(Name = 'Cleanup Candidate', Personal_Email__c = email,
            RecordTypeId = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Candidates').getRecordTypeId());
        insert a;
        return a;
    }

    @IsTest
    static void automaticPostsWithAnAddressSendNoEmail() {
        Account a = candidate('cleanup.cand@example.com');
        List<String> bodies = new List<String>{
            '[Candidate reply] Subject: Re: x\nMessage: reach me at cleanup.cand@example.com',
            '[Unverified reply] From: cleanup.cand@example.com | Subject: x\nMessage: hi',
            '[Candidate email] From: Cleanup Candidate | Subject: x\nMessage: cleanup.cand@example.com',
            '[Interview Round 1] Java | Round 1 | Online | today cleanup.cand@example.com',
            '[Availability] #FollowUp\nSent email to cleanup.cand@example.com\nSubject: x'
        };
        List<FeedItem> posts = new List<FeedItem>();
        for (String b : bodies) posts.add(new FeedItem(ParentId = a.Id, Body = b, Type = 'TextPost'));
        insert posts;
        System.assertEquals(0, ChatterEmailBridge.emailsSentInTest, 'automatic posts must not email the candidate');
        System.assertEquals(0, [SELECT COUNT() FROM FeedComment WHERE ParentId = :a.Id]);
    }

    @IsTest
    static void manualPostStillEmailsTheCandidate() {
        // 18-12-2026: only when the Chatter Email Bridge setting is switched on
        ChatterEmailBridge.testBridgeEnabled = true;
        Account a = candidate('cleanup.manual@example.com');
        insert new FeedItem(ParentId = a.Id, Body = 'Hi cleanup.manual@example.com, please share your notice period.', Type = 'TextPost');
        System.assertEquals(1, ChatterEmailBridge.emailsSentInTest, 'manual posts keep working as designed');
    }

    @IsTest
    static void manualPostIsNotEmailedByDefault() {
        Account a = candidate('cleanup.default@example.com');
        FeedItem p = new FeedItem(ParentId = a.Id, Body = 'Hi cleanup.default@example.com, please share your notice period.', Type = 'TextPost');
        insert p;
        System.assertEquals(0, ChatterEmailBridge.emailsSentInTest, 'Chatter is internal by default');
        List<FeedComment> notes = [SELECT CommentBody FROM FeedComment WHERE FeedItemId = :p.Id];
        System.assertEquals(1, notes.size());
        System.assertEquals(ChatterEmailBridge.NOT_EMAILED_NOTE, notes[0].CommentBody);
    }

    @IsTest
    static void postWithoutCandidateAddressGetsNoNote() {
        Account a = candidate('cleanup.other@example.com');
        FeedItem p = new FeedItem(ParentId = a.Id, Body = 'Internal: cc manager@othercompany.com', Type = 'TextPost');
        insert p;
        System.assertEquals(0, [SELECT COUNT() FROM FeedComment WHERE FeedItemId = :p.Id]);
    }
}