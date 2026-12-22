@IsTest
private class ConnectServicesTest {

    private static User createRecruiterUser(Boolean assignConnectPerms) {
        String uniq = String.valueOf(Datetime.now().getTime()) + Math.abs(Crypto.getRandomInteger());
        User u = new User(
            FirstName = 'Connect',
            LastName = 'Recruiter',
            Alias = 'crec',
            Email = 'connect.recruiter.' + uniq + '@quadrobay.com',
            Username = 'connect.recruiter.' + uniq + '@quadrobay.com.test',
            ProfileId = UserInfo.getProfileId(),
            TimeZoneSidKey = 'Asia/Kolkata',
            LocaleSidKey = 'en_US',
            EmailEncodingKey = 'UTF-8',
            LanguageLocaleKey = 'en_US'
        );
        insert u;

        if (assignConnectPerms) {
            List<PermissionSet> psList = [
                SELECT Id FROM PermissionSet
                WHERE Name IN ('Connect_Recruiter', 'Candidate_Communication_Center_Access')
            ];
            List<PermissionSetAssignment> assignments = new List<PermissionSetAssignment>();
            for (PermissionSet ps : psList) {
                assignments.add(new PermissionSetAssignment(AssigneeId = u.Id, PermissionSetId = ps.Id));
            }
            insert assignments;
        }
        return u;
    }

    private static Account createCandidate(String name, String email, Boolean doNotContact) {
        Id rtId = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Candidates').getRecordTypeId();
        Account a = new Account(
            Name = name,
            RecordTypeId = rtId,
            Personal_Email__c = email,
            Designation__c = 'Salesforce Engineer',
            Do_Not_Contact__c = doNotContact
        );
        insert a;
        return a;
    }

    @IsTest
    static void testAuthorizedSendContinuationAndClose() {
        User recruiter = createRecruiterUser(true);
        System.runAs(recruiter) {
            Account cand = createCandidate('Aarav Mehta', 'aarav.connect@example.com', false);
            ContentVersion cv = new ContentVersion(
                Title = 'JD_Role',
                PathOnClient = 'JD_Role.pdf',
                VersionData = Blob.valueOf('JD PDF'),
                FirstPublishLocationId = cand.Id
            );
            insert cv;
            Id docId = [SELECT ContentDocumentId FROM ContentVersion WHERE Id = :cv.Id].ContentDocumentId;

            ConnectConversationService.SendMessagePayload p1 = new ConnectConversationService.SendMessagePayload();
            p1.accountId = cand.Id;
            p1.recipientEmail = 'aarav.connect@example.com';
            p1.subject = 'Opportunity for {!Job_Role}';
            p1.htmlBody = '<p>Hello {!First_Name}, are you available?</p>';
            p1.plainBody = 'Hello {!First_Name}, are you available?';
            p1.templateName = 'Job Opportunity';
            p1.attachmentIds = new List<Id>{ docId };
            p1.includeReplyLink = true;
            p1.clientSubmissionKey = 'SUB-C1';

            Test.startTest();
            ConnectConversationService.ConnectContext ctx = ConnectConversationService.getConnectContext(cand.Id);
            System.assertEquals(true, ctx.connectEnabled);
            System.assertEquals(true, ctx.canSend);

            ConnectConversationService.SendOutcome r1 =
                ConnectConversationService.sendCandidateConnectEmail(JSON.serialize(p1));
            System.assertEquals(true, r1.success);
            System.assertEquals('QB-0001', r1.conversationRef);
            System.assertEquals('Waiting for Candidate', r1.status);

            // Continue the exact same conversation QB-0001
            ConnectConversationService.SendMessagePayload p2 = new ConnectConversationService.SendMessagePayload();
            p2.accountId = cand.Id;
            p2.conversationRef = r1.conversationRef;
            p2.recipientEmail = 'aarav.connect@example.com';
            p2.subject = 'Follow-up';
            p2.htmlBody = '<p>Checking in again.</p>';
            p2.plainBody = 'Checking in again.';
            p2.includeReplyLink = true;
            p2.clientSubmissionKey = 'SUB-C2';

            ConnectConversationService.SendOutcome r2 =
                ConnectConversationService.sendCandidateConnectEmail(JSON.serialize(p2));
            System.assertEquals(true, r2.success);
            System.assertEquals('QB-0001', r2.conversationRef);

            List<ConnectConversationService.MessageEntry> timeline =
                ConnectConversationService.getTimeline(cand.Id);
            System.assertEquals(2, timeline.size());

            // Close conversation and verify subsequent send is blocked
            String closedMsg = ConnectConversationService.closeConversation(cand.Id, r1.conversationRef);
            System.assert(closedMsg.contains('closed'));

            p2.clientSubmissionKey = 'SUB-C3';
            Boolean blockedClosed = false;
            try {
                ConnectConversationService.sendCandidateConnectEmail(JSON.serialize(p2));
            } catch (AuraHandledException e) {
                blockedClosed = true;
            }
            System.assertEquals(true, blockedClosed, 'Closed conversation must block new sends');
            Test.stopTest();
        }
    }

    @IsTest
    static void testUnauthorizedDoNotContactAndFeatureSwitch() {
        User auth = createRecruiterUser(true);
        User unauth = createRecruiterUser(false);
        Account openCand;
        System.runAs(auth) {
            openCand = createCandidate('No Perm', 'noperm@example.com', false);
        }

        System.runAs(unauth) {
            ConnectConversationService.SendMessagePayload p = new ConnectConversationService.SendMessagePayload();
            p.accountId = openCand.Id;
            p.recipientEmail = 'noperm@example.com';
            p.subject = 'Sub';
            p.plainBody = 'Body';
            p.clientSubmissionKey = 'SUB-UNAUTH-1';

            Boolean blocked = false;
            // 17-12-2026: the test user gets the running admin's profile, which may grant the permission; force "no permission"
            ConnectConversationService.testRecruiterPermOverride = false;
            try {
                ConnectConversationService.sendCandidateConnectEmail(JSON.serialize(p));
            } catch (AuraHandledException e) {
                blocked = true;
            }
            ConnectConversationService.testRecruiterPermOverride = null;
            System.assertEquals(true, blocked, 'Unauthorized user must be denied');
        }

        System.runAs(auth) {
            Account dncCand = createCandidate('DNC Cand', 'dnc@example.com', true);
            ConnectConversationService.SendMessagePayload dncPayload = new ConnectConversationService.SendMessagePayload();
            dncPayload.accountId = dncCand.Id;
            dncPayload.recipientEmail = 'dnc@example.com';
            dncPayload.subject = 'Hi';
            dncPayload.plainBody = 'Hello';
            dncPayload.clientSubmissionKey = 'SUB-DNC-1';

            Boolean blockedDnc = false;
            try {
                ConnectConversationService.sendCandidateConnectEmail(JSON.serialize(dncPayload));
            } catch (AuraHandledException e) {
                blockedDnc = true;
            }
            System.assertEquals(true, blockedDnc, 'Do Not Contact must prevent sending');

            // Feature switch off
            ConnectConfigService.Settings offCfg = new ConnectConfigService.Settings();
            offCfg.enabled = false;
            ConnectConfigService.testOverride = offCfg;
            ConnectConversationService.ConnectContext disabledCtx = ConnectConversationService.getConnectContext(dncCand.Id);
            System.assertEquals(false, disabledCtx.connectEnabled);

            Boolean blockedSwitch = false;
            try {
                ConnectConversationService.sendCandidateConnectEmail(JSON.serialize(dncPayload));
            } catch (AuraHandledException e) {
                blockedSwitch = true;
            }
            System.assertEquals(true, blockedSwitch, 'Feature switch must block sending when disabled');
            ConnectConfigService.testOverride = null;
        }
    }

    @IsTest
    static void testInboundEmailReplyFallbackAndDedupe() {
        User recruiter = createRecruiterUser(true);
        System.runAs(recruiter) {
            Account cand = createCandidate('Meera Nair', 'meera.connect@example.com', false);
            ConnectConversationService.SendMessagePayload p = new ConnectConversationService.SendMessagePayload();
            p.accountId = cand.Id;
            p.recipientEmail = 'meera.connect@example.com';
            p.subject = 'Interview Slot';
            p.plainBody = 'Please confirm your slot.';
            p.clientSubmissionKey = 'SUB-EM-1';
            ConnectConversationService.SendOutcome out =
                ConnectConversationService.sendCandidateConnectEmail(JSON.serialize(p));

            ConnectInboundEmailHandler handler = new ConnectInboundEmailHandler();
            Messaging.InboundEnvelope env = new Messaging.InboundEnvelope();

            // Mismatched sender must be rejected
            Messaging.InboundEmail spoof = new Messaging.InboundEmail();
            spoof.fromAddress = 'stranger@example.com';
            spoof.subject = 'Re: [' + out.conversationRef + '] Interview Slot';
            spoof.plainTextBody = 'Spoof reply';
            spoof.messageId = '<msg-spoof-1@example.com>';
            System.assertEquals(false, handler.handleInboundEmail(spoof, env).success);

            // Genuine reply with attachment
            Messaging.InboundEmail validEmail = new Messaging.InboundEmail();
            validEmail.fromAddress = 'meera.connect@example.com';
            validEmail.subject = 'Re: [' + out.conversationRef + '] Interview Slot';
            validEmail.plainTextBody = 'Tuesday 11 AM works great.';
            validEmail.messageId = '<msg-valid-1@example.com>';
            Messaging.InboundEmail.BinaryAttachment att = new Messaging.InboundEmail.BinaryAttachment();
            att.fileName = 'Meera_Updated.pdf';
            att.body = Blob.valueOf('Updated PDF');
            validEmail.binaryAttachments = new List<Messaging.InboundEmail.BinaryAttachment>{ att };

            Test.startTest();
            ConnectNotificationService.customNotificationsSent = 0;
            ConnectNotificationService.internalEmailsSent = 0;
            Messaging.InboundEmailResult r1 = handler.handleInboundEmail(validEmail, env);
            // Duplicate messageId ignored cleanly without creating a second Inbound row
            Messaging.InboundEmailResult r2 = handler.handleInboundEmail(validEmail, env);
            Test.stopTest();

            System.assertEquals(true, r1.success, 'Expected success, got: ' + r1.message);
            System.assertEquals(true, r2.success, 'Expected success on duplicate, got: ' + r2.message);
            System.assertEquals(1, [
                SELECT COUNT() FROM Candidate_Communication__c
                WHERE Candidate_Account__c = :cand.Id AND Direction__c = 'Inbound'
            ]);
            System.assertEquals(1, ConnectNotificationService.customNotificationsSent);
            System.assertEquals(1, ConnectNotificationService.internalEmailsSent);
        }
    }
}