@IsTest
private class CandidateReplyPortalControllerTest {

    private static User createRecruiterUser() {
        String uniq = String.valueOf(Datetime.now().getTime()) + Math.abs(Crypto.getRandomInteger());
        User u = new User(
            FirstName = 'Portal',
            LastName = 'Setup',
            Alias = 'pset',
            Email = 'portal.setup.' + uniq + '@quadrobay.com',
            Username = 'portal.setup.' + uniq + '@quadrobay.com.test',
            ProfileId = UserInfo.getProfileId(),
            TimeZoneSidKey = 'Asia/Kolkata',
            LocaleSidKey = 'en_US',
            EmailEncodingKey = 'UTF-8',
            LanguageLocaleKey = 'en_US'
        );
        insert u;
        List<PermissionSet> psList = [
            SELECT Id FROM PermissionSet
            WHERE Name IN ('Connect_Recruiter', 'Candidate_Communication_Center_Access')
        ];
        List<PermissionSetAssignment> assignments = new List<PermissionSetAssignment>();
        for (PermissionSet ps : psList) {
            assignments.add(new PermissionSetAssignment(AssigneeId = u.Id, PermissionSetId = ps.Id));
        }
        insert assignments;
        return u;
    }

    private static Account createCandidate(String name, String email) {
        Id rtId = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Candidates').getRecordTypeId();
        Account a = new Account(
            Name = name,
            RecordTypeId = rtId,
            Personal_Email__c = email
        );
        insert a;
        return a;
    }

    private static Candidate_Communication__c createRootConversation(
        Id accountId,
        String convRef,
        String recipient,
        String rawToken,
        Datetime expiresAt,
        Boolean revoked,
        String status
    ) {
        Candidate_Communication__c root = new Candidate_Communication__c(
            Candidate_Account__c = accountId,
            Conversation_Ref__c = convRef,
            Direction__c = 'Outbound',
            Source__c = 'Recruiter Console',
            Channel__c = 'Email',
            Recipient__c = recipient,
            Subject__c = '[' + convRef + '] Interview Opportunity',
            Message_Body__c = 'Hi, please let us know your availability.',
            Sender__c = UserInfo.getUserId(),
            Responsible_Recruiter__c = UserInfo.getUserId(),
            Sent_Date__c = Datetime.now(),
            Delivery_Status__c = 'Sent',
            Conversation_Status__c = status,
            Reply_Token_Hash__c = ConnectTokenService.hashToken(rawToken),
            Reply_Token_Expires_At__c = expiresAt,
            Reply_Token_Revoked__c = revoked,
            Reply_Count__c = 0
        );
        insert root;
        return root;
    }

    @IsTest
    static void testValidTokenMultipleRepliesDedupeAndNotification() {
        User setupUser = createRecruiterUser();
        System.runAs(setupUser) {
            Account candA = createCandidate('Candidate Alpha', 'alpha@example.com');
            Account candB = createCandidate('Candidate Beta', 'beta@example.com');

            String tokenA = ConnectTokenService.generateToken(168).rawToken;
            String tokenB = ConnectTokenService.generateToken(168).rawToken;
            Candidate_Communication__c rootA = createRootConversation(
                candA.Id, 'QB-0101', 'alpha@example.com', tokenA, Datetime.now().addHours(24), false, 'Waiting for Candidate'
            );
            createRootConversation(
                candB.Id, 'QB-0102', 'beta@example.com', tokenB, Datetime.now().addHours(24), false, 'Waiting for Candidate'
            );

            PageReference pr = Page.CandidateReplyPage;
            pr.getParameters().put('token', tokenA);
            Test.setCurrentPage(pr);

            Test.startTest();
            CandidateReplyPortalController ctrl = new CandidateReplyPortalController();
            System.assertEquals(true, ctrl.isValidLink);
            System.assertEquals('QB-0101', ctrl.conversationRef);
            System.assertEquals(1, ctrl.threadMessages.size());

            // Candidate A reply #1 with valid PDF attachment
            ctrl.replyBody = 'I am available tomorrow at 3 PM.';
            ctrl.attachmentFileName = 'Alpha_CV.pdf';
            ctrl.attachmentBody = Blob.valueOf('PDF bytes');
            String firstNonce = ctrl.submissionNonce;
            ConnectNotificationService.customNotificationsSent = 0;
            ctrl.submitReply();

            System.assertEquals(true, ctrl.isSubmitted, 'Expected submitReply to succeed; error=' + String.valueOf(ctrl.errorMessage));
            System.assertEquals(1, ConnectNotificationService.customNotificationsSent);

            // Duplicate submit with same nonce must be blocked
            ctrl.submissionNonce = firstNonce;
            ctrl.replyBody = 'Duplicate attempt';
            ctrl.submitReply();
            System.assertEquals(false, ctrl.isSubmitted);
            System.assert(ctrl.errorMessage.contains('already been submitted'));

            // Multiple replies allowed in same conversation with fresh nonce
            ctrl.submissionNonce = 'fresh-nonce-2';
            ctrl.replyBody = 'Also sharing my notice period: 15 days.';
            ctrl.attachmentBody = null;
            ctrl.submitReply();
            System.assertEquals(true, ctrl.isSubmitted, 'Expected submitReply to succeed; error=' + String.valueOf(ctrl.errorMessage));
            Test.stopTest();

            Candidate_Communication__c updatedRoot = [
                SELECT Conversation_Status__c, Reply_Count__c FROM Candidate_Communication__c WHERE Id = :rootA.Id
            ];
            System.assertEquals('Waiting for Recruiter', updatedRoot.Conversation_Status__c);
            System.assertEquals(2, updatedRoot.Reply_Count__c);
            // Candidate B remains completely isolated (0 inbound)
            System.assertEquals(0, [
                SELECT COUNT() FROM Candidate_Communication__c
                WHERE Candidate_Account__c = :candB.Id AND Direction__c = 'Inbound'
            ]);
        }
    }

    @IsTest
    static void testInvalidExpiredRevokedClosedAndAttachmentValidation() {
        User setupUser = createRecruiterUser();
        System.runAs(setupUser) {
            Account cand = createCandidate('Guard Candidate', 'guard@example.com');
            String expiredTok = ConnectTokenService.generateToken(1).rawToken;
            String revokedTok = ConnectTokenService.generateToken(1).rawToken;
            String closedTok = ConnectTokenService.generateToken(1).rawToken;
            String validTok = ConnectTokenService.generateToken(24).rawToken;

            createRootConversation(cand.Id, 'QB-0201', 'guard@example.com', expiredTok, Datetime.now().addHours(-1), false, 'Waiting for Candidate');
            createRootConversation(cand.Id, 'QB-0202', 'guard@example.com', revokedTok, Datetime.now().addHours(24), true, 'Waiting for Candidate');
            createRootConversation(cand.Id, 'QB-0203', 'guard@example.com', closedTok, Datetime.now().addHours(24), false, 'Closed');
            createRootConversation(cand.Id, 'QB-0204', 'guard@example.com', validTok, Datetime.now().addHours(24), false, 'Waiting for Candidate');

            // Invalid token
            PageReference pInv = Page.CandidateReplyPage;
            pInv.getParameters().put('token', 'completely-bogus-token');
            Test.setCurrentPage(pInv);
            System.assertEquals(false, new CandidateReplyPortalController().isValidLink);

            // Expired token
            PageReference pExp = Page.CandidateReplyPage;
            pExp.getParameters().put('token', expiredTok);
            Test.setCurrentPage(pExp);
            System.assertEquals(false, new CandidateReplyPortalController().isValidLink);

            // Revoked token
            PageReference pRev = Page.CandidateReplyPage;
            pRev.getParameters().put('token', revokedTok);
            Test.setCurrentPage(pRev);
            System.assertEquals(false, new CandidateReplyPortalController().isValidLink);

            // Closed conversation
            PageReference pCls = Page.CandidateReplyPage;
            pCls.getParameters().put('token', closedTok);
            Test.setCurrentPage(pCls);
            System.assertEquals(false, new CandidateReplyPortalController().isValidLink);

            // Attachment extension validation + rate limit
            ConnectConfigService.Settings cfg = new ConnectConfigService.Settings();
            cfg.enabled = true;
            cfg.maxRepliesPerHour = 1;
            cfg.maxAttachmentMb = 5;
            ConnectConfigService.testOverride = cfg;

            PageReference pOk = Page.CandidateReplyPage;
            pOk.getParameters().put('token', validTok);
            Test.setCurrentPage(pOk);
            CandidateReplyPortalController ctrl = new CandidateReplyPortalController();
            ctrl.replyBody = 'Bad file';
            ctrl.attachmentFileName = 'malware.exe';
            ctrl.attachmentBody = Blob.valueOf('MZ');
            ctrl.submitReply();
            System.assertEquals(false, ctrl.isSubmitted);
            System.assert(ctrl.errorMessage.contains('Unsupported attachment'));

            // First valid reply hits hourly limit=1, second must be rate-limited
            ctrl.attachmentBody = null;
            ctrl.attachmentFileName = null;
            ctrl.replyBody = 'First valid';
            ctrl.submitReply();
            System.assertEquals(true, ctrl.isSubmitted, 'Expected submitReply to succeed; error=' + String.valueOf(ctrl.errorMessage));

            ctrl.submissionNonce = 'nonce-rate-2';
            ctrl.replyBody = 'Second hits rate limit';
            ctrl.submitReply();
            System.assertEquals(false, ctrl.isSubmitted);
            System.assert(ctrl.errorMessage.contains('Rate limit'));
            ConnectConfigService.testOverride = null;
        }
    }
}