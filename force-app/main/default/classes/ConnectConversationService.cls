/**
 * Two-way recruiter email composer and conversation timeline controller for iBRAVE Connect.
 * Reuses Candidate_Communication__c and CandidateEmailService templates/merge utilities without
 * modifying any previously developed classes or LWCs.
 */
public with sharing class ConnectConversationService {

    public static final String PERM_CONNECT_RECRUITER = 'Connect_Recruiter_Access';
    public static final String PERM_CLOSE_CONVERSATION = 'Connect_Close_Conversation';
    public static final String PERM_EDIT_RECIPIENT = 'Candidate_Comm_Edit_Recipient';

    @TestVisible private static Boolean testRecruiterPermOverride;
    @TestVisible private static Boolean testClosePermOverride;
    @TestVisible private static Boolean testEditRecipientOverride;
    @TestVisible private static String testUserTypeOverride;
    @TestVisible private static Boolean testForceEmailFailure = false;

    public class FileOption {
        @AuraEnabled public Id documentId;
        @AuraEnabled public String title;
        @AuraEnabled public String extension;
        @AuraEnabled public Long sizeBytes;
        @AuraEnabled public String createdLabel;
    }

    public class ConversationSummary {
        @AuraEnabled public String conversationRef;
        @AuraEnabled public String subject;
        @AuraEnabled public String status;
        @AuraEnabled public String responsibleRecruiterName;
        @AuraEnabled public Datetime lastActivity;
        @AuraEnabled public String lastActivityFormatted;
        @AuraEnabled public Integer messageCount = 0;
        @AuraEnabled public Integer replyCount = 0;
        @AuraEnabled public Boolean isClosed = false;
    }

    public class MessageEntry {
        @AuraEnabled public Id id;
        @AuraEnabled public String name;
        @AuraEnabled public String conversationRef;
        @AuraEnabled public String direction;
        @AuraEnabled public String source;
        @AuraEnabled public String channel;
        @AuraEnabled public String senderLabel;
        @AuraEnabled public String recipient;
        @AuraEnabled public String subject;
        @AuraEnabled public String body;
        @AuraEnabled public String deliveryStatus;
        @AuraEnabled public String conversationStatus;
        @AuraEnabled public String responsibleRecruiterName;
        @AuraEnabled public String attachmentIds;
        @AuraEnabled public Datetime sentDate;
        @AuraEnabled public String sentDateFormatted;
        @AuraEnabled public String errorMessage;
        @AuraEnabled public Boolean isInbound = false;
        @AuraEnabled public Boolean isOutbound = false;
    }

    public class ConnectContext {
        @AuraEnabled public Boolean connectEnabled = true;
        @AuraEnabled public Boolean canSend = false;
        @AuraEnabled public Boolean canClose = false;
        @AuraEnabled public Boolean canEditRecipient = false;
        @AuraEnabled public Id accountId;
        @AuraEnabled public String candidateName;
        @AuraEnabled public String candidateEmail;
        @AuraEnabled public Boolean doNotContact = false;
        @AuraEnabled public Boolean emailOptedOut = false;
        @AuraEnabled public String portalBaseUrl;
        @AuraEnabled public Map<String, String> mergeValues = new Map<String, String>();
        @AuraEnabled public List<CandidateEmailService.TemplateDefinition> templates = new List<CandidateEmailService.TemplateDefinition>();
        @AuraEnabled public List<FileOption> availableFiles = new List<FileOption>();
        @AuraEnabled public List<ConversationSummary> conversations = new List<ConversationSummary>();
        @AuraEnabled public List<MessageEntry> messages = new List<MessageEntry>();
    }

    public class SendMessagePayload {
        public Id accountId;
        public String conversationRef;
        public String recipientEmail;
        public String subject;
        public String htmlBody;
        public String plainBody;
        public String templateName;
        public List<Id> attachmentIds;
        public Boolean includeReplyLink;
        public String clientSubmissionKey;
    }

    public class SendOutcome {
        @AuraEnabled public Boolean success = false;
        @AuraEnabled public String conversationRef;
        @AuraEnabled public String status;
        @AuraEnabled public String message;
        @AuraEnabled public MessageEntry entry;
    }

    @AuraEnabled
    public static ConnectContext getConnectContext(Id accountId) {
        ensureReadAuthorized(accountId);

        ConnectConfigService.Settings cfg = ConnectConfigService.getSettings();
        ConnectContext ctx = new ConnectContext();
        ctx.connectEnabled = cfg.enabled;
        ctx.portalBaseUrl = cfg.portalBaseUrl;
        ctx.canSend = hasRecruiterPermission();
        ctx.canClose = hasClosePermission();
        ctx.canEditRecipient = hasEditRecipientPermission();

        Account acc = queryCandidateAccount(accountId);
        Contact candContact = queryCandidateContact(accountId);

        ctx.accountId = acc.Id;
        ctx.candidateName = acc.Name;
        String rawEmail = String.isNotBlank(acc.Personal_Email__c)
            ? acc.Personal_Email__c
            : (candContact != null ? candContact.Email : null);
        String validEmail = AiJson.normalizeEmail(rawEmail);
        ctx.candidateEmail = String.isNotBlank(validEmail) ? validEmail : rawEmail;
        ctx.doNotContact = (acc.Do_Not_Contact__c == true);
        ctx.emailOptedOut = (acc.Email_Opt_Out__c == true)
            || (candContact != null && candContact.HasOptedOutOfEmail == true);

        if (!ctx.connectEnabled) {
            return ctx;
        }

        ctx.mergeValues = buildMergeValues(acc);
        ctx.templates = CandidateEmailService.getEmailTemplates();
        ctx.availableFiles = queryCandidateFiles(accountId);
        populateTimeline(ctx, accountId);
        return ctx;
    }

    @AuraEnabled
    public static List<MessageEntry> getTimeline(Id accountId) {
        ensureReadAuthorized(accountId);
        ConnectConfigService.ensureEnabled();
        ConnectContext tmp = new ConnectContext();
        populateTimeline(tmp, accountId);
        return tmp.messages;
    }

    @AuraEnabled
    public static SendOutcome sendCandidateConnectEmail(String payloadJson) {
        ConnectConfigService.ensureEnabled();
        SendMessagePayload req = parsePayload(payloadJson);
        ensureSendAuthorized(req.accountId);
        ensureNoDuplicateSubmission(req.clientSubmissionKey);

        Account acc = queryCandidateAccount(req.accountId);
        Contact candContact = queryCandidateContact(req.accountId);

        if (acc.Do_Not_Contact__c == true) {
            throw auraError('Do Not Contact is enabled on this Candidate Account. Outbound communication is blocked.');
        }
        if (acc.Email_Opt_Out__c == true || (candContact != null && candContact.HasOptedOutOfEmail == true)) {
            throw auraError('This candidate has opted out of email communication.');
        }

        String defaultEmail = AiJson.normalizeEmail(
            String.isNotBlank(acc.Personal_Email__c) ? acc.Personal_Email__c : (candContact != null ? candContact.Email : null)
        );
        String targetEmail = AiJson.normalizeEmail(req.recipientEmail);
        if (targetEmail == null) {
            throw auraError('A valid candidate email address is required.');
        }
        if (defaultEmail != targetEmail && !hasEditRecipientPermission()) {
            throw auraError('You are not authorized to modify the candidate recipient email address.');
        }

        String rawPlain = String.isNotBlank(req.plainBody) ? req.plainBody : stripHtml(req.htmlBody);
        String rawHtml = String.isNotBlank(req.htmlBody)
            ? req.htmlBody
            : (String.isNotBlank(rawPlain) ? rawPlain.escapeHtml4().replace('\n', '<br/>') : '');
        if (String.isBlank(req.subject) || String.isBlank(rawPlain)) {
            throw auraError('Email subject and message body are required.');
        }

        Map<String, String> mergeMap = buildMergeValues(acc);
        String resolvedSubject = CandidateEmailService.resolveMergeFields(req.subject.trim(), mergeMap);
        String resolvedHtml = sanitizeHtml(CandidateEmailService.resolveMergeFields(rawHtml, mergeMap));
        String resolvedPlain = CandidateEmailService.resolveMergeFields(rawPlain, mergeMap);

        List<String> unresolved = CandidateEmailService.findUnresolvedTokens(resolvedSubject, resolvedPlain);
        if (!unresolved.isEmpty()) {
            throw auraError('Unresolved merge fields detected: ' + String.join(unresolved, ', ') + '.');
        }

        // Resolve or create Conversation_Ref__c (QB-0001) and verify it is not Closed
        Candidate_Communication__c existingRoot = null;
        String convRef;
        if (String.isNotBlank(req.conversationRef)) {
            convRef = req.conversationRef.trim();
            existingRoot = findConversationRoot(acc.Id, convRef);
            if (existingRoot == null) {
                throw auraError('Selected conversation reference was not found for this candidate.');
            }
            if (existingRoot.Conversation_Status__c == 'Closed') {
                throw auraError('Conversation ' + convRef + ' is closed and cannot accept new messages.');
            }
        } else {
            convRef = generateNextConversationRef();
        }

        String subjectWithRef = resolvedSubject.contains('[' + convRef + ']')
            ? resolvedSubject
            : '[' + convRef + '] ' + resolvedSubject;

        // 18-12-2026: a message in an existing conversation keeps the conversation's first subject and
        // points at the candidate's last email (In-Reply-To / References), so mail apps show one thread.
        ThreadHeaders thread = existingRoot != null ? threadHeaders(existingRoot.Id, convRef) : null;
        if (thread != null && String.isNotBlank(thread.subject)) {
            subjectWithRef = thread.subject;
        }

        ConnectConfigService.Settings cfg = ConnectConfigService.getSettings();
        Boolean addReplyLink = false; // 17-12-2026: "Reply to Qbay" portal link turned off; candidates reply by email (was: req.includeReplyLink, default true)
        ConnectTokenService.GeneratedToken tokenInfo = addReplyLink
            ? ConnectTokenService.generateToken(cfg.tokenExpiryHours)
            : null;
        String replyUrl = (tokenInfo != null && String.isNotBlank(cfg.portalBaseUrl))
            ? ConnectTokenService.buildPortalReplyUrl(cfg.portalBaseUrl, tokenInfo.rawToken)
            : null;

        List<Messaging.EmailFileAttachment> attachments = loadAuthorizedAttachments(acc.Id, req.attachmentIds);

        String finalHtml = buildOutgoingEmailHtml(acc.Name, resolvedHtml, convRef, replyUrl);
        String finalPlain = resolvedPlain
            + (String.isNotBlank(replyUrl) ? '\n\nReply securely to QuadroBay (' + convRef + '): ' + replyUrl : '');
        // 18-12-2026: "Reference: [QB-]" footer removed; the reference stays in the subject (and replies also match by address)

        Messaging.SingleEmailMessage mail = new Messaging.SingleEmailMessage();
        mail.setToAddresses(new List<String>{ targetEmail });
        mail.setSubject(subjectWithRef.left(255));
        if (thread != null && String.isNotBlank(thread.inReplyTo)) {
            mail.setInReplyTo(thread.inReplyTo);
            mail.setReferences(thread.references);
        }
        mail.setHtmlBody(finalHtml);
        mail.setPlainTextBody(finalPlain);
        mail.setUseSignature(false);
        // 17-12-2026: replies go to the Candidate_Replies email service (logged on the conversation and Chatter);
        // without that service, to the recruiter as before.
        mail.setReplyTo(replyToAddress());
        mail.setSenderDisplayName(UserInfo.getName());
        if (!attachments.isEmpty()) {
            mail.setFileAttachments(attachments);
        }

        Boolean sentOk = false;
        String errorMsg;
        String providerRef;

        if (Test.isRunningTest() && testForceEmailFailure) {
            errorMsg = 'Simulated email delivery failure.';
        } else {
            try {
                Messaging.SendEmailResult[] results = Messaging.sendEmail(new List<Messaging.SingleEmailMessage>{ mail }, false);
                if (results != null && !results.isEmpty() && results[0].isSuccess()) {
                    sentOk = true;
                    providerRef = 'Messaging.SingleEmailMessage accepted for ' + targetEmail;
                } else if (results != null && !results.isEmpty() && results[0].getErrors() != null && !results[0].getErrors().isEmpty()) {
                    Messaging.SendEmailError se = results[0].getErrors()[0];
                    errorMsg = se.getStatusCode() + ': ' + se.getMessage();
                } else {
                    errorMsg = 'Email send failed.';
                }
            } catch (Exception e) {
                errorMsg = e.getMessage();
                UtilityClass.createElog(e, 'ConnectConversationService', 'sendCandidateConnectEmail');
            }
        }

        // Rotate prior active token on existing root when continuing a conversation.
        // 18-12-2026: the status moves to 'Waiting for Candidate' on every follow-up; since the portal link was
        // turned off (17-12-2026) there is no token, and the conversation stayed 'Waiting for Recruiter'.
        if (sentOk && existingRoot != null) {
            Candidate_Communication__c rootUpdate = new Candidate_Communication__c(
                Id = existingRoot.Id,
                Conversation_Status__c = 'Waiting for Candidate',
                Responsible_Recruiter__c = UserInfo.getUserId()
            );
            if (tokenInfo != null) {
                rootUpdate.Reply_Token_Hash__c = tokenInfo.tokenHash;
                rootUpdate.Reply_Token_Expires_At__c = tokenInfo.expiresAt;
                rootUpdate.Reply_Token_Revoked__c = false;
            }
            Database.update(rootUpdate, AccessLevel.USER_MODE);
        }

        String attachmentStr = (req.attachmentIds != null && !req.attachmentIds.isEmpty())
            ? String.join(req.attachmentIds, ',').left(255)
            : null;

        Candidate_Communication__c logRec = new Candidate_Communication__c(
            Candidate_Account__c = acc.Id,
            Parent_Communication__c = existingRoot != null ? existingRoot.Id : null,
            Conversation_Ref__c = convRef,
            Direction__c = 'Outbound',
            Source__c = 'Recruiter Console',
            Channel__c = 'Email',
            Recipient__c = targetEmail.left(255),
            Subject__c = subjectWithRef.left(255),
            Message_Body__c = resolvedPlain.left(32768),
            Template_Name__c = String.isNotBlank(req.templateName) ? req.templateName.left(255) : 'Custom Message',
            Sender__c = UserInfo.getUserId(),
            Responsible_Recruiter__c = UserInfo.getUserId(),
            Sent_Date__c = Datetime.now(),
            Delivery_Status__c = sentOk ? 'Sent' : 'Failed',
            Conversation_Status__c = sentOk ? 'Waiting for Candidate' : 'Failed',
            Error_Message__c = errorMsg != null ? errorMsg.left(32768) : null,
            External_Provider_Reference__c = providerRef != null ? providerRef.left(32768) : null,
            Client_Submission_Key__c = req.clientSubmissionKey.left(100),
            Attachment_Document_Ids__c = attachmentStr,
            Reply_Token_Hash__c = (sentOk && existingRoot == null && tokenInfo != null) ? tokenInfo.tokenHash : null,
            Reply_Token_Expires_At__c = (sentOk && existingRoot == null && tokenInfo != null) ? tokenInfo.expiresAt : null,
            Reply_Token_Revoked__c = false
        );
        Database.insert(logRec, AccessLevel.USER_MODE);

        // 17-12-2026: Chatter thread. A new conversation starts an "[Email sent]" post; a follow-up is added as a
        // comment under it. Candidate replies are then added as comments too (CandidateReplyChatterPoster).
        if (sentOk) {
            if (existingRoot == null) {
                CandidateChatterThread.start(acc.Id, logRec.Id, targetEmail, subjectWithRef, resolvedPlain);
            } else if (!CandidateChatterThread.comment(existingRoot.Id,
                    '[Email sent] Subject: ' + subjectWithRef + '\n' + CandidateChatterThread.preview(resolvedPlain))) {
                CandidateChatterThread.start(acc.Id, existingRoot.Id, targetEmail, subjectWithRef, resolvedPlain);
            }
        }

        SendOutcome out = new SendOutcome();
        out.success = sentOk;
        out.conversationRef = convRef;
        out.status = sentOk ? 'Waiting for Candidate' : 'Failed';
        out.message = sentOk
            ? 'Email sent to ' + targetEmail + ' under conversation ' + convRef + '.'
            : (String.isNotBlank(errorMsg) ? errorMsg : 'Email delivery failed.');
        out.entry = toMessageEntry(querySingleCommunication(logRec.Id));
        return out;
    }

    @AuraEnabled
    public static String closeConversation(Id accountId, String conversationRef) {
        ConnectConfigService.ensureEnabled();
        ensureReadAuthorized(accountId);
        if (!hasClosePermission()) {
            throw auraError('You do not have permission to close conversations.');
        }
        if (String.isBlank(conversationRef)) {
            throw auraError('Conversation reference is required.');
        }

        Candidate_Communication__c root = findConversationRoot(accountId, conversationRef.trim());
        if (root == null) {
            throw auraError('Conversation ' + conversationRef + ' was not found.');
        }

        ConnectTokenService.revokeConversationTokens(accountId, conversationRef.trim());
        Candidate_Communication__c closeUpdate = new Candidate_Communication__c(
            Id = root.Id,
            Conversation_Status__c = 'Closed',
            Reply_Token_Revoked__c = true
        );
        Database.update(closeUpdate, AccessLevel.USER_MODE);
        return 'Conversation ' + conversationRef + ' has been closed and its reply link revoked.';
    }

    // =====================================================================
    // Security & Query Helpers
    // =====================================================================

    private static void ensureReadAuthorized(Id accountId) {
        if (accountId == null) {
            throw auraError('Candidate Account ID is required.');
        }
        String uType = String.isNotBlank(testUserTypeOverride) ? testUserTypeOverride : UserInfo.getUserType();
        if (uType != 'Standard') {
            throw auraError('iBRAVE Connect is restricted to authenticated internal Salesforce users.');
        }
        if (!Schema.SObjectType.Account.isAccessible()
            || !Schema.SObjectType.Candidate_Communication__c.isAccessible()) {
            throw auraError('Insufficient permissions to view iBRAVE Connect conversations.');
        }
    }

    private static void ensureSendAuthorized(Id accountId) {
        ensureReadAuthorized(accountId);
        if (!hasRecruiterPermission()
            || !Schema.SObjectType.Candidate_Communication__c.isCreateable()) {
            throw auraError('You are not authorized to send candidate emails. Assign the Connect Recruiter permission set.');
        }
    }

    private static Boolean hasRecruiterPermission() {
        if (Test.isRunningTest() && testRecruiterPermOverride != null) {
            return testRecruiterPermOverride;
        }
        return FeatureManagement.checkPermission(PERM_CONNECT_RECRUITER);
    }

    private static Boolean hasClosePermission() {
        if (Test.isRunningTest() && testClosePermOverride != null) {
            return testClosePermOverride;
        }
        return FeatureManagement.checkPermission(PERM_CLOSE_CONVERSATION);
    }

    private static Boolean hasEditRecipientPermission() {
        if (Test.isRunningTest() && testEditRecipientOverride != null) {
            return testEditRecipientOverride;
        }
        return FeatureManagement.checkPermission(PERM_EDIT_RECIPIENT);
    }

    private static void ensureNoDuplicateSubmission(String key) {
        if (String.isBlank(key)) {
            throw auraError('Submission key is missing. Please retry.');
        }
        List<Candidate_Communication__c> existing = [
            SELECT Id
            FROM Candidate_Communication__c
            WHERE Client_Submission_Key__c = :key.left(100)
            WITH USER_MODE
            LIMIT 1
        ];
        if (!existing.isEmpty()) {
            throw auraError('Duplicate submission prevented: this email has already been processed.');
        }
    }

    private static Account queryCandidateAccount(Id accountId) {
        List<Account> accs = [
            SELECT Id, Name, Personal_Email__c, Phone, Designation__c, Current_Organization__c,
                   Current_Location__c, Preferred_location__c, Years_of_Experience__c,
                   Do_Not_Contact__c, Email_Opt_Out__c
            FROM Account
            WHERE Id = :accountId
            WITH USER_MODE
            LIMIT 1
        ];
        if (accs.isEmpty()) {
            throw auraError('Candidate Account not found or inaccessible.');
        }
        return accs[0];
    }

    private static Contact queryCandidateContact(Id accountId) {
        try {
            List<Contact> cons = [
                SELECT Id, Email, HasOptedOutOfEmail
                FROM Contact
                WHERE AccountId = :accountId
                  AND Candidate_Contact__c = true
                WITH USER_MODE
                ORDER BY CreatedDate DESC
                LIMIT 1
            ];
            return cons.isEmpty() ? null : cons[0];
        } catch (Exception e) {
            return null;
        }
    }

    private static Map<String, String> buildMergeValues(Account acc) {
        Map<String, String> vals = new Map<String, String>();
        if (String.isNotBlank(acc.Name)) {
            vals.put('Candidate_Name', acc.Name);
            vals.put('First_Name', acc.Name.contains(' ') ? acc.Name.substringBefore(' ') : acc.Name);
        }
        if (String.isNotBlank(UserInfo.getName())) vals.put('Recruiter_Name', UserInfo.getName());
        if (String.isNotBlank(UserInfo.getUserEmail())) vals.put('Recruiter_Email', UserInfo.getUserEmail());
        if (String.isNotBlank(acc.Designation__c)) vals.put('Job_Role', acc.Designation__c);

        try {
            List<Interview__c> interviews = [
                SELECT Scheduled_Date_Time__c, Interview_Mode__c, Opportunity__r.Name, Opportunity__r.Account.Name
                FROM Interview__c
                WHERE Candidate_Name__c = :acc.Id
                WITH USER_MODE
                ORDER BY Scheduled_Date_Time__c DESC NULLS LAST, CreatedDate DESC
                LIMIT 1
            ];
            if (!interviews.isEmpty()) {
                Interview__c iv = interviews[0];
                if (iv.Opportunity__r != null && String.isNotBlank(iv.Opportunity__r.Name)) {
                    vals.put('Job_Role', iv.Opportunity__r.Name);
                }
                if (iv.Opportunity__r != null && iv.Opportunity__r.Account != null
                    && String.isNotBlank(iv.Opportunity__r.Account.Name)) {
                    vals.put('Company_Name', iv.Opportunity__r.Account.Name);
                }
                if (iv.Scheduled_Date_Time__c != null) {
                    vals.put('Interview_Date', iv.Scheduled_Date_Time__c.format('dd MMM yyyy'));
                    vals.put('Interview_Time', iv.Scheduled_Date_Time__c.format('h:mm a'));
                }
                if (String.isNotBlank(iv.Interview_Mode__c)) {
                    vals.put('Interview_Location', iv.Interview_Mode__c);
                }
            }
        } catch (Exception ignore) {}
        return vals;
    }

    private static List<FileOption> queryCandidateFiles(Id accountId) {
        List<FileOption> out = new List<FileOption>();
        try {
            for (ContentDocumentLink cdl : [
                SELECT ContentDocumentId, ContentDocument.Title, ContentDocument.FileExtension,
                       ContentDocument.ContentSize, ContentDocument.CreatedDate
                FROM ContentDocumentLink
                WHERE LinkedEntityId = :accountId
                WITH USER_MODE
                ORDER BY ContentDocument.CreatedDate DESC
                LIMIT 25
            ]) {
                FileOption fo = new FileOption();
                fo.documentId = cdl.ContentDocumentId;
                fo.title = cdl.ContentDocument.Title;
                fo.extension = cdl.ContentDocument.FileExtension;
                fo.sizeBytes = cdl.ContentDocument.ContentSize;
                fo.createdLabel = cdl.ContentDocument.CreatedDate != null
                    ? cdl.ContentDocument.CreatedDate.format('dd MMM yyyy')
                    : '';
                out.add(fo);
            }
        } catch (Exception ignore) {}
        return out;
    }

    private static List<Messaging.EmailFileAttachment> loadAuthorizedAttachments(Id accountId, List<Id> docIdsList) {
        List<Messaging.EmailFileAttachment> attachments = new List<Messaging.EmailFileAttachment>();
        if (docIdsList == null || docIdsList.isEmpty()) {
            return attachments;
        }
        if (docIdsList.size() > CandidateEmailService.MAX_ATTACHMENTS) {
            throw auraError('You can attach at most ' + CandidateEmailService.MAX_ATTACHMENTS + ' files per email.');
        }
        Set<Id> docIds = new Set<Id>(docIdsList);
        Set<Id> allowedIds = new Set<Id>();
        for (ContentDocumentLink cdl : [
            SELECT ContentDocumentId
            FROM ContentDocumentLink
            WHERE LinkedEntityId = :accountId
              AND ContentDocumentId IN :docIds
            WITH USER_MODE
        ]) {
            allowedIds.add(cdl.ContentDocumentId);
        }
        if (allowedIds.size() != docIds.size()) {
            for (ContentDocument cd : [
                SELECT Id
                FROM ContentDocument
                WHERE Id IN :docIds
                  AND OwnerId = :UserInfo.getUserId()
                WITH USER_MODE
            ]) {
                allowedIds.add(cd.Id);
            }
        }
        if (allowedIds.size() != docIds.size()) {
            throw auraError('One or more selected attachments are not accessible on this Candidate Account.');
        }

        Long totalBytes = 0;
        for (ContentVersion cv : [
            SELECT Title, FileExtension, PathOnClient, VersionData, ContentSize
            FROM ContentVersion
            WHERE ContentDocumentId IN :allowedIds
              AND IsLatest = true
            WITH USER_MODE
        ]) {
            totalBytes += (cv.ContentSize != null ? cv.ContentSize : 0);
            if (totalBytes > CandidateEmailService.MAX_TOTAL_ATTACHMENT_BYTES) {
                throw auraError('Total attachment size exceeds the 10 MB limit.');
            }
            Messaging.EmailFileAttachment att = new Messaging.EmailFileAttachment();
            String fileName = String.isNotBlank(cv.PathOnClient)
                ? cv.PathOnClient
                : (cv.Title + (String.isNotBlank(cv.FileExtension) ? '.' + cv.FileExtension : ''));
            att.setFileName(fileName);
            att.setBody(cv.VersionData);
            attachments.add(att);
        }
        return attachments;
    }

    private static void populateTimeline(ConnectContext ctx, Id accountId) {
        List<Candidate_Communication__c> rows = [
            SELECT Id, Name, Conversation_Ref__c, Parent_Communication__c, Direction__c, Source__c,
                   Channel__c, Recipient__c, Subject__c, Message_Body__c, Delivery_Status__c,
                   Conversation_Status__c, Sender__c, Sender__r.Name, Responsible_Recruiter__c,
                   Responsible_Recruiter__r.Name, Attachment_Document_Ids__c, Sent_Date__c,
                   CreatedDate, Error_Message__c, Reply_Count__c
            FROM Candidate_Communication__c
            WHERE Candidate_Account__c = :accountId
            WITH USER_MODE
            ORDER BY Sent_Date__c ASC NULLS LAST, CreatedDate ASC
            LIMIT 250
        ];

        Map<String, ConversationSummary> summaryByRef = new Map<String, ConversationSummary>();
        for (Candidate_Communication__c r : rows) {
            MessageEntry m = toMessageEntry(r);
            ctx.messages.add(m);

            if (String.isNotBlank(r.Conversation_Ref__c)) {
                ConversationSummary cs = summaryByRef.get(r.Conversation_Ref__c);
                if (cs == null) {
                    cs = new ConversationSummary();
                    cs.conversationRef = r.Conversation_Ref__c;
                    cs.subject = r.Subject__c;
                    cs.status = String.isNotBlank(r.Conversation_Status__c) ? r.Conversation_Status__c : r.Delivery_Status__c;
                    cs.responsibleRecruiterName = m.responsibleRecruiterName;
                    summaryByRef.put(r.Conversation_Ref__c, cs);
                }
                cs.messageCount++;
                if (r.Direction__c == 'Inbound') {
                    cs.replyCount++;
                }
                if (r.Parent_Communication__c == null && String.isNotBlank(r.Conversation_Status__c)) {
                    cs.status = r.Conversation_Status__c;
                    cs.isClosed = (r.Conversation_Status__c == 'Closed');
                }
                if (m.sentDate != null && (cs.lastActivity == null || m.sentDate > cs.lastActivity)) {
                    cs.lastActivity = m.sentDate;
                    cs.lastActivityFormatted = m.sentDateFormatted;
                }
            }
        }
        ctx.conversations.addAll(summaryByRef.values());
    }

    /** 18-12-2026: subject and reply headers that keep a follow-up in the same email thread. */
    public class ThreadHeaders {
        public String subject;
        public String inReplyTo;
        public String references;
    }

    @TestVisible
    private static ThreadHeaders threadHeaders(Id rootId, String convRef) {
        ThreadHeaders t = new ThreadHeaders();
        List<Candidate_Communication__c> root = [
            SELECT Subject__c FROM Candidate_Communication__c WHERE Id = :rootId LIMIT 1
        ];
        if (!root.isEmpty() && String.isNotBlank(root[0].Subject__c)) {
            String s = root[0].Subject__c.trim();
            t.subject = s.contains('[' + convRef + ']') ? s : '[' + convRef + '] ' + s;
        }
        List<String> ids = new List<String>();
        for (Candidate_Communication__c c : [
            SELECT Email_Message_Id__c FROM Candidate_Communication__c
            WHERE (Id = :rootId OR Parent_Communication__c = :rootId)
              AND Direction__c = 'Inbound' AND Email_Message_Id__c != null
            ORDER BY CreatedDate ASC, Id ASC
        ]) {
            String m = c.Email_Message_Id__c.trim();
            if (!m.startsWith('<')) m = '<' + m + '>';
            if (!ids.contains(m)) ids.add(m);
        }
        if (!ids.isEmpty()) {
            t.inReplyTo = ids[ids.size() - 1];
            while (ids.size() > 10) ids.remove(0);
            t.references = String.join(ids, ' ');
        }
        return t;
    }

    private static Candidate_Communication__c findConversationRoot(Id accountId, String conversationRef) {
        List<Candidate_Communication__c> roots = [
            SELECT Id, Candidate_Account__c, Conversation_Ref__c, Conversation_Status__c,
                   Reply_Token_Hash__c, Reply_Token_Expires_At__c, Reply_Token_Revoked__c,
                   Responsible_Recruiter__c
            FROM Candidate_Communication__c
            WHERE Candidate_Account__c = :accountId
              AND Conversation_Ref__c = :conversationRef
              AND Parent_Communication__c = null
            WITH USER_MODE
            ORDER BY CreatedDate ASC
            LIMIT 1
        ];
        return roots.isEmpty() ? null : roots[0];
    }

    private static String generateNextConversationRef() {
        Integer maxSeq = 0;
        for (Candidate_Communication__c r : [
            SELECT Conversation_Ref__c
            FROM Candidate_Communication__c
            WHERE Conversation_Ref__c LIKE 'QB-%'
            WITH USER_MODE
            ORDER BY CreatedDate DESC
            LIMIT 200
        ]) {
            String numPart = r.Conversation_Ref__c.substringAfter('QB-');
            if (Pattern.matches('^\\d+$', numPart)) {
                Integer n = Integer.valueOf(numPart);
                if (n > maxSeq) maxSeq = n;
            }
        }
        Integer nextNum = maxSeq + 1;
        String padded = String.valueOf(nextNum);
        while (padded.length() < 4) {
            padded = '0' + padded;
        }
        return 'QB-' + padded;
    }

    private static Candidate_Communication__c querySingleCommunication(Id logId) {
        return [
            SELECT Id, Name, Conversation_Ref__c, Parent_Communication__c, Direction__c, Source__c,
                   Channel__c, Recipient__c, Subject__c, Message_Body__c, Delivery_Status__c,
                   Conversation_Status__c, Sender__c, Sender__r.Name, Responsible_Recruiter__c,
                   Responsible_Recruiter__r.Name, Attachment_Document_Ids__c, Sent_Date__c,
                   CreatedDate, Error_Message__c
            FROM Candidate_Communication__c
            WHERE Id = :logId
            WITH USER_MODE
            LIMIT 1
        ];
    }

    private static MessageEntry toMessageEntry(Candidate_Communication__c r) {
        MessageEntry m = new MessageEntry();
        m.id = r.Id;
        m.name = r.Name;
        m.conversationRef = r.Conversation_Ref__c;
        m.direction = String.isNotBlank(r.Direction__c) ? r.Direction__c : 'Outbound';
        m.source = String.isNotBlank(r.Source__c) ? r.Source__c : 'Recruiter Console';
        m.channel = r.Channel__c;
        m.isInbound = (m.direction == 'Inbound');
        m.isOutbound = !m.isInbound;
        m.senderLabel = m.isInbound
            ? (String.isNotBlank(r.Recipient__c) ? r.Recipient__c : 'Candidate')
            : (r.Sender__r != null ? r.Sender__r.Name : UserInfo.getName());
        m.recipient = r.Recipient__c;
        m.subject = r.Subject__c;
        m.body = r.Message_Body__c;
        m.deliveryStatus = r.Delivery_Status__c;
        m.conversationStatus = r.Conversation_Status__c;
        m.responsibleRecruiterName = r.Responsible_Recruiter__r != null
            ? r.Responsible_Recruiter__r.Name
            : (r.Sender__r != null ? r.Sender__r.Name : '');
        m.attachmentIds = r.Attachment_Document_Ids__c;
        m.sentDate = r.Sent_Date__c != null ? r.Sent_Date__c : r.CreatedDate;
        m.sentDateFormatted = m.sentDate != null ? m.sentDate.format('dd MMM yyyy, h:mm a') : '';
        m.errorMessage = r.Error_Message__c;
        return m;
    }

    /** The active "Candidate_Replies" email service address, or the sender's own email when it is not set up. */
    @TestVisible
    private static String replyToAddress() {
        try {
            for (EmailServicesAddress a : [
                SELECT LocalPart, EmailDomainName FROM EmailServicesAddress
                WHERE IsActive = true AND Function.FunctionName = 'Candidate_Replies' AND Function.IsActive = true
                LIMIT 1
            ]) {
                return a.LocalPart + '@' + a.EmailDomainName;
            }
        } catch (Exception e) {
            UtilityClass.createElog(e, 'ConnectConversationService', 'replyToAddress');
        }
        return UserInfo.getUserEmail();
    }

    private static String buildOutgoingEmailHtml(String candidateName, String innerHtml, String convRef, String replyUrl) {
        String portalBlock = '';
        if (String.isNotBlank(replyUrl)) {
            portalBlock = '<div style="margin-top:24px;padding:16px;background:#f8fafc;border:1px solid #cbd5e1;border-radius:8px;">'
                + '<p style="margin:0 0 12px 0;font-size:13px;color:#334155;">'
                + 'Continue this conversation securely without logging in (Reference: <strong>' + convRef.escapeHtml4() + '</strong>):</p>'
                + '<a href="' + replyUrl.escapeHtml4() + '" style="background:#2563eb;color:#ffffff;padding:10px 18px;text-decoration:none;border-radius:6px;font-weight:600;display:inline-block;">Reply to Qbay</a>'
                + '</div>';
        }
        return '<div style="font-family: Arial, sans-serif; font-size: 14px; line-height: 1.6; color: #0f172a; max-width: 640px;">'
            + innerHtml
            + portalBlock
            // 18-12-2026: "Conversation Reference: [QB-]" footer removed; the subject still carries the reference
            + '</div>';
    }

    private static String stripHtml(String html) {
        if (String.isBlank(html)) return '';
        return html.replaceAll('<[^>]+>', ' ').replaceAll('\\s+', ' ').trim();
    }

    private static String sanitizeHtml(String html) {
        if (String.isBlank(html)) return '';
        return html
            .replaceAll('(?is)<script[^>]*>.*?</script>', '')
            .replaceAll('(?is)\\son\\w+\\s*=\\s*("[^"]*"|\'[^\']*\'|[^\\s>]+)', '')
            .replaceAll('(?is)javascript\\s*:', '');
    }

    private static SendMessagePayload parsePayload(String payloadJson) {
        if (String.isBlank(payloadJson)) throw auraError('Email payload is required.');
        try {
            return (SendMessagePayload) JSON.deserialize(payloadJson, SendMessagePayload.class);
        } catch (Exception e) {
            throw auraError('Invalid email payload format.');
        }
    }

    private static AuraHandledException auraError(String msg) {
        AuraHandledException ex = new AuraHandledException(msg);
        ex.setMessage(msg);
        return ex;
    }
}