/**
 * Secure controller for the Candidate Communication Center LWC.
 * Enforces internal user verification, CRUD/FLS checks, custom permissions,
 * candidate opt-in/opt-out rules, merge-field validation, duplicate send protection,
 * and strict Account-isolated communication history.
 */
public with sharing class CandidateCommunicationController {

    public static final String PERM_SEND = 'Candidate_Comm_Send';
    public static final String PERM_EDIT_RECIPIENT = 'Candidate_Comm_Edit_Recipient';

    @TestVisible private static Boolean testSendPermissionOverride;
    @TestVisible private static Boolean testEditRecipientOverride;
    @TestVisible private static String testUserTypeOverride;

    public class FileOption {
        @AuraEnabled public Id documentId;
        @AuraEnabled public String title;
        @AuraEnabled public String extension;
        @AuraEnabled public Long sizeBytes;
        @AuraEnabled public String createdLabel;
    }

    public class HistoryItem {
        @AuraEnabled public Id id;
        @AuraEnabled public String name;
        @AuraEnabled public String channel;
        @AuraEnabled public String recipient;
        @AuraEnabled public String subject;
        @AuraEnabled public String body;
        @AuraEnabled public String preview;
        @AuraEnabled public String templateName;
        @AuraEnabled public String senderName;
        @AuraEnabled public Datetime sentDate;
        @AuraEnabled public String sentDateFormatted;
        @AuraEnabled public String status;
        @AuraEnabled public String providerMessageId;
        @AuraEnabled public String errorMessage;
        @AuraEnabled public String attachmentIds;
    }

    public class CommunicationContext {
        @AuraEnabled public Id accountId;
        @AuraEnabled public String candidateName;
        @AuraEnabled public String firstName;
        @AuraEnabled public String designation;
        @AuraEnabled public String candidateEmail;
        @AuraEnabled public String rawPhone;
        @AuraEnabled public String whatsappNumber;
        @AuraEnabled public String countryCode;
        @AuraEnabled public Boolean whatsappNumberValid = false;
        @AuraEnabled public String whatsappNumberError;
        @AuraEnabled public Boolean emailAvailable = false;
        @AuraEnabled public Boolean whatsappAvailable = false;
        @AuraEnabled public Boolean emailOptedOut = false;
        @AuraEnabled public Boolean whatsappOptedIn = false;
        @AuraEnabled public Boolean canSend = false;
        @AuraEnabled public Boolean canEditRecipient = false;
        @AuraEnabled public String availabilitySummary;
        @AuraEnabled public Datetime lastCommunicationDate;
        @AuraEnabled public String lastCommunicationFormatted;
        @AuraEnabled public Map<String, String> mergeValues = new Map<String, String>();
        @AuraEnabled public List<CandidateEmailService.TemplateDefinition> emailTemplates = new List<CandidateEmailService.TemplateDefinition>();
        @AuraEnabled public List<CandidateWhatsAppService.TemplateOption> whatsappTemplates = new List<CandidateWhatsAppService.TemplateOption>();
        @AuraEnabled public List<FileOption> availableFiles = new List<FileOption>();
        @AuraEnabled public List<HistoryItem> history = new List<HistoryItem>();
    }

    public class EmailRequestPayload {
        public Id accountId;
        public String recipientEmail;
        public String subject;
        public String body;
        public String templateName;
        public List<Id> attachmentIds;
        public String clientSubmissionKey;
    }

    public class WhatsAppRequestPayload {
        public Id accountId;
        public String templateName;
        public String templateLabel;
        public String languageCode;
        public String previewBody;
        public List<String> bodyParameters;
        public String clientSubmissionKey;
    }

    public class SendOutcome {
        @AuraEnabled public Boolean success = false;
        @AuraEnabled public String status;
        @AuraEnabled public String message;
        @AuraEnabled public String providerMessageId;
        @AuraEnabled public HistoryItem entry;
    }

    @AuraEnabled
    public static CommunicationContext getCommunicationContext(Id accountId) {
        ensureInternalUserAndReadAccess(accountId);

        Account acc = queryCandidateAccount(accountId);
        Contact candContact = queryCandidateContact(accountId);

        CommunicationContext ctx = new CommunicationContext();
        ctx.accountId = acc.Id;
        ctx.candidateName = acc.Name;
        ctx.firstName = extractFirstName(acc.Name);
        ctx.designation = acc.Designation__c;

        String rawEmail = String.isNotBlank(acc.Personal_Email__c)
            ? acc.Personal_Email__c
            : (candContact != null ? candContact.Email : null);
        String validEmail = AiJson.normalizeEmail(rawEmail);
        ctx.candidateEmail = String.isNotBlank(validEmail) ? validEmail : rawEmail;

        ctx.emailOptedOut = (acc.Email_Opt_Out__c == true)
            || (candContact != null && candContact.HasOptedOutOfEmail == true);

        ctx.rawPhone = String.isNotBlank(acc.Phone)
            ? acc.Phone
            : (String.isNotBlank(acc.Phone_Normalized__c) ? acc.Phone_Normalized__c : (candContact != null ? candContact.Phone : null));
        CandidateWhatsAppService.PhoneInfo pi = CandidateWhatsAppService.parsePhone(ctx.rawPhone);
        ctx.whatsappNumber = pi.isValid ? pi.displayNumber : ctx.rawPhone;
        ctx.countryCode = pi.countryCode;
        ctx.whatsappNumberValid = pi.isValid;
        ctx.whatsappNumberError = pi.validationError;
        ctx.whatsappOptedIn = (acc.WhatsApp_Opt_In__c == true);

        ctx.canSend = hasSendPermission();
        ctx.canEditRecipient = hasEditRecipientPermission();

        ctx.emailAvailable = (validEmail != null) && !ctx.emailOptedOut;
        ctx.whatsappAvailable = pi.isValid && ctx.whatsappOptedIn;
        ctx.availabilitySummary = buildAvailabilitySummary(validEmail != null, ctx.emailOptedOut, pi.isValid, ctx.whatsappOptedIn);

        ctx.mergeValues = buildMergeValues(acc, ctx.firstName);
        ctx.emailTemplates = CandidateEmailService.getEmailTemplates();
        ctx.whatsappTemplates = CandidateWhatsAppService.getApprovedTemplates();
        ctx.availableFiles = queryCandidateFiles(accountId);
        ctx.history = queryHistory(accountId);

        if (!ctx.history.isEmpty()) {
            ctx.lastCommunicationDate = ctx.history[0].sentDate;
            ctx.lastCommunicationFormatted = ctx.history[0].sentDateFormatted;
        }
        return ctx;
    }

    @AuraEnabled
    public static List<HistoryItem> getCommunicationHistory(Id accountId) {
        ensureInternalUserAndReadAccess(accountId);
        return queryHistory(accountId);
    }

    @AuraEnabled
    public static SendOutcome sendEmailCommunication(String payloadJson) {
        EmailRequestPayload req = parseEmailPayload(payloadJson);
        ensureSendAuthorized(req.accountId);
        ensureNoDuplicateSubmission(req.clientSubmissionKey);

        Account acc = queryCandidateAccount(req.accountId);
        Contact candContact = queryCandidateContact(req.accountId);

        Boolean emailOptedOut = (acc.Email_Opt_Out__c == true)
            || (candContact != null && candContact.HasOptedOutOfEmail == true);
        if (emailOptedOut) {
            throw auraError('This candidate has opted out of email communication.');
        }

        String defaultEmail = AiJson.normalizeEmail(
            String.isNotBlank(acc.Personal_Email__c) ? acc.Personal_Email__c : (candContact != null ? candContact.Email : null)
        );
        String targetEmail = AiJson.normalizeEmail(req.recipientEmail);
        if (targetEmail == null) {
            throw auraError('A valid candidate email address is required before sending.');
        }
        if (defaultEmail != targetEmail && !hasEditRecipientPermission()) {
            throw auraError('You are not authorized to change the candidate recipient email address.');
        }

        Map<String, String> mergeMap = buildMergeValues(acc, extractFirstName(acc.Name));
        String resolvedSubject = CandidateEmailService.resolveMergeFields(req.subject, mergeMap);
        String resolvedBody = CandidateEmailService.resolveMergeFields(req.body, mergeMap);
        List<String> unresolved = CandidateEmailService.findUnresolvedTokens(resolvedSubject, resolvedBody);
        if (!unresolved.isEmpty()) {
            throw auraError('Missing or unresolved merge fields: ' + String.join(unresolved, ', ') + '. Please fill or remove them before sending.');
        }

        // Candidate email replies (17-12-2026): when the "Candidate_Replies" email service is active, tag the subject
        // with a conversation reference and send replies there, so ConnectInboundEmailHandler can log them.
        // Without that service nothing changes: same subject, Reply-To = the recruiter.
        String replyAddress = candidateReplyAddress();
        String convRef = replyAddress == null ? null : newConversationRef();
        if (convRef != null) {
            resolvedSubject = resolvedSubject.trim() + ' [' + convRef + ']';
        }

        CandidateEmailService.EmailSendRequest emailReq = new CandidateEmailService.EmailSendRequest();
        emailReq.accountId = acc.Id;
        emailReq.recipientEmail = targetEmail;
        emailReq.subject = resolvedSubject;
        emailReq.body = resolvedBody;
        emailReq.replyToEmail = replyAddress != null ? replyAddress : UserInfo.getUserEmail();
        emailReq.senderDisplayName = UserInfo.getName();
        emailReq.contentDocumentIds = req.attachmentIds;

        CandidateEmailService.EmailSendResult sendRes = CandidateEmailService.sendCandidateEmail(emailReq);

        String attachmentStr = (req.attachmentIds != null && !req.attachmentIds.isEmpty())
            ? String.join(req.attachmentIds, ',')
            : null;

        Candidate_Communication__c logRec = insertCommunicationLog(
            acc.Id,
            'Email',
            targetEmail,
            resolvedSubject,
            resolvedBody,
            req.templateName,
            sendRes.status,
            null,
            sendRes.errorMessage,
            sendRes.providerReference,
            req.clientSubmissionKey,
            attachmentStr
        );
        if (convRef != null) {
            markConversationRoot(logRec.Id, convRef, sendRes.success == true);
        }

        SendOutcome outcome = new SendOutcome();
        outcome.success = sendRes.success;
        outcome.status = sendRes.status;
        outcome.message = sendRes.success
            ? 'Email sent to ' + targetEmail + '.'
            : (String.isNotBlank(sendRes.errorMessage) ? sendRes.errorMessage : 'Email delivery failed.');
        outcome.entry = toHistoryItem(querySingleLog(logRec.Id));
        return outcome;
    }

    @AuraEnabled
    public static SendOutcome sendWhatsAppCommunication(String payloadJson) {
        WhatsAppRequestPayload req = parseWhatsAppPayload(payloadJson);
        ensureSendAuthorized(req.accountId);
        ensureNoDuplicateSubmission(req.clientSubmissionKey);

        Account acc = queryCandidateAccount(req.accountId);
        if (acc.WhatsApp_Opt_In__c != true) {
            throw auraError('Candidate WhatsApp Opt-In is not enabled on this Account. Business-initiated WhatsApp messages require explicit opt-in.');
        }

        Contact candContact = queryCandidateContact(req.accountId);
        String rawPhone = String.isNotBlank(acc.Phone)
            ? acc.Phone
            : (String.isNotBlank(acc.Phone_Normalized__c) ? acc.Phone_Normalized__c : (candContact != null ? candContact.Phone : null));
        CandidateWhatsAppService.PhoneInfo pi = CandidateWhatsAppService.parsePhone(rawPhone);
        if (!pi.isValid) {
            throw auraError(String.isNotBlank(pi.validationError) ? pi.validationError : 'Candidate WhatsApp number is invalid or missing.');
        }
        if (String.isBlank(req.templateName)) {
            throw auraError('Please select an approved WhatsApp template before sending.');
        }

        // Perform HTTP callout BEFORE any DML to prevent uncommitted-work exceptions
        CandidateWhatsAppService.WhatsAppSendResult waRes = CandidateWhatsAppService.sendApprovedTemplate(
            pi.e164Digits,
            req.templateName,
            req.languageCode,
            req.bodyParameters
        );

        String loggedBody = String.isNotBlank(req.previewBody)
            ? req.previewBody
            : ('Template: ' + req.templateName + ' | Parameters: ' + JSON.serialize(req.bodyParameters));

        Candidate_Communication__c logRec = insertCommunicationLog(
            acc.Id,
            'WhatsApp',
            pi.displayNumber,
            String.isNotBlank(req.templateLabel) ? req.templateLabel : req.templateName,
            loggedBody,
            req.templateName,
            waRes.status,
            waRes.providerMessageId,
            waRes.errorMessage,
            waRes.providerReference,
            req.clientSubmissionKey,
            null
        );

        SendOutcome outcome = new SendOutcome();
        outcome.success = waRes.success;
        outcome.status = waRes.status;
        outcome.providerMessageId = waRes.providerMessageId;
        outcome.message = waRes.success
            ? 'WhatsApp message accepted by provider (' + waRes.status + ').'
            : (String.isNotBlank(waRes.errorMessage) ? waRes.errorMessage : 'WhatsApp send failed.');
        outcome.entry = toHistoryItem(querySingleLog(logRec.Id));
        return outcome;
    }

    // =====================================================================
    // Security, Queries & Helpers
    // =====================================================================

    private static void ensureInternalUserAndReadAccess(Id accountId) {
        if (accountId == null) {
            throw auraError('Candidate Account ID is required.');
        }
        String uType = String.isNotBlank(testUserTypeOverride) ? testUserTypeOverride : UserInfo.getUserType();
        if (uType != 'Standard') {
            throw auraError('Candidate Communication Center is restricted to internal Salesforce users.');
        }
        if (!Schema.SObjectType.Account.isAccessible()
            || !Schema.SObjectType.Candidate_Communication__c.isAccessible()
            || !Schema.SObjectType.Account.fields.WhatsApp_Opt_In__c.isAccessible()
            || !Schema.SObjectType.Account.fields.Email_Opt_Out__c.isAccessible()) {
            throw auraError('You do not have permission to view Candidate Communication Center. Please request the Candidate Communication Center Access permission set.');
        }
    }

    private static void ensureSendAuthorized(Id accountId) {
        ensureInternalUserAndReadAccess(accountId);
        if (!hasSendPermission() || !Schema.SObjectType.Candidate_Communication__c.isCreateable()) {
            throw auraError('You are not authorized to send candidate communications. Assign Candidate Communication Center Access.');
        }
    }

    private static Boolean hasSendPermission() {
        if (Test.isRunningTest() && testSendPermissionOverride != null) {
            return testSendPermissionOverride;
        }
        return FeatureManagement.checkPermission(PERM_SEND);
    }

    private static Boolean hasEditRecipientPermission() {
        if (Test.isRunningTest() && testEditRecipientOverride != null) {
            return testEditRecipientOverride;
        }
        return FeatureManagement.checkPermission(PERM_EDIT_RECIPIENT);
    }

    private static void ensureNoDuplicateSubmission(String submissionKey) {
        if (String.isBlank(submissionKey)) {
            throw auraError('Submission key is missing. Please retry sending.');
        }
        List<Candidate_Communication__c> existing = [
            SELECT Id
            FROM Candidate_Communication__c
            WHERE Client_Submission_Key__c = :submissionKey.left(100)
            WITH USER_MODE
            LIMIT 1
        ];
        if (!existing.isEmpty()) {
            throw auraError('Duplicate submission prevented: this message was already processed.');
        }
    }

    private static Account queryCandidateAccount(Id accountId) {
        List<Account> accs = [
            SELECT Id, Name, RecordType.DeveloperName, Personal_Email__c, Phone, Phone_Normalized__c,
                   Designation__c, Current_Organization__c, WhatsApp_Opt_In__c, Email_Opt_Out__c
            FROM Account
            WHERE Id = :accountId
            WITH USER_MODE
            LIMIT 1
        ];
        if (accs.isEmpty()) {
            throw auraError('Candidate Account not found or you do not have access to this record.');
        }
        return accs[0];
    }

    private static Contact queryCandidateContact(Id accountId) {
        try {
            List<Contact> cons = [
                SELECT Id, Email, Phone, HasOptedOutOfEmail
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

    private static Map<String, String> buildMergeValues(Account acc, String firstName) {
        Map<String, String> vals = new Map<String, String>();
        if (String.isNotBlank(acc.Name)) vals.put('Candidate_Name', acc.Name);
        if (String.isNotBlank(firstName)) vals.put('First_Name', firstName);
        if (String.isNotBlank(UserInfo.getName())) vals.put('Recruiter_Name', UserInfo.getName());
        if (String.isNotBlank(UserInfo.getUserEmail())) vals.put('Recruiter_Email', UserInfo.getUserEmail());
        if (String.isNotBlank(acc.Designation__c)) vals.put('Job_Role', acc.Designation__c);

        // Enrich strictly from real Interview__c / Job_Match__c records if accessible (never invent missing fields)
        try {
            List<Interview__c> interviews = [
                SELECT Scheduled_Date_Time__c, Interview_Mode__c, Opportunity__r.Name,
                       Opportunity__r.Account.Name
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

        if (!vals.containsKey('Company_Name')) {
            try {
                List<Job_Match__c> matches = [
                    SELECT Opportunity_Name__r.Name, Opportunity_Name__r.Account.Name
                    FROM Job_Match__c
                    WHERE Candidate_Name__c = :acc.Id
                    WITH USER_MODE
                    ORDER BY Match_Score__c DESC NULLS LAST
                    LIMIT 1
                ];
                if (!matches.isEmpty() && matches[0].Opportunity_Name__r != null) {
                    if (!vals.containsKey('Job_Role') && String.isNotBlank(matches[0].Opportunity_Name__r.Name)) {
                        vals.put('Job_Role', matches[0].Opportunity_Name__r.Name);
                    }
                    if (matches[0].Opportunity_Name__r.Account != null
                        && String.isNotBlank(matches[0].Opportunity_Name__r.Account.Name)) {
                        vals.put('Company_Name', matches[0].Opportunity_Name__r.Account.Name);
                    }
                }
            } catch (Exception ignore) {}
        }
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

    private static List<HistoryItem> queryHistory(Id accountId) {
        List<HistoryItem> out = new List<HistoryItem>();
        for (Candidate_Communication__c rec : [
            SELECT Id, Name, Channel__c, Recipient__c, Subject__c, Message_Body__c,
                   Template_Name__c, Sender__c, Sender__r.Name, Sent_Date__c,
                   Delivery_Status__c, Provider_Message_Id__c, Error_Message__c,
                   Attachment_Document_Ids__c, CreatedDate
            FROM Candidate_Communication__c
            WHERE Candidate_Account__c = :accountId
            WITH USER_MODE
            ORDER BY Sent_Date__c DESC NULLS LAST, CreatedDate DESC
            LIMIT 100
        ]) {
            out.add(toHistoryItem(rec));
        }
        return out;
    }

    private static Candidate_Communication__c querySingleLog(Id logId) {
        return [
            SELECT Id, Name, Channel__c, Recipient__c, Subject__c, Message_Body__c,
                   Template_Name__c, Sender__c, Sender__r.Name, Sent_Date__c,
                   Delivery_Status__c, Provider_Message_Id__c, Error_Message__c,
                   Attachment_Document_Ids__c, CreatedDate
            FROM Candidate_Communication__c
            WHERE Id = :logId
            WITH USER_MODE
            LIMIT 1
        ];
    }

    public static final String REPLY_SERVICE_NAME = 'Candidate_Replies';
    @TestVisible private static String testReplyAddressOverride; // tests: 'none' = no service, any other value = that address

    /** The active Candidate_Replies email service address, or null when it is missing or inactive. */
    @TestVisible
    private static String candidateReplyAddress() {
        if (Test.isRunningTest() && testReplyAddressOverride != null) {
            return testReplyAddressOverride == 'none' ? null : testReplyAddressOverride;
        }
        try {
            for (EmailServicesAddress a : [
                SELECT LocalPart, EmailDomainName FROM EmailServicesAddress
                WHERE IsActive = true AND Function.FunctionName = :REPLY_SERVICE_NAME AND Function.IsActive = true
                LIMIT 1
            ]) {
                return a.LocalPart + '@' + a.EmailDomainName;
            }
        } catch (Exception e) {
            UtilityClass.createElog(e, 'CandidateCommunicationController', 'candidateReplyAddress');
        }
        return null;
    }

    /** A new, unused reference such as QB-482913 (the format ConnectInboundEmailHandler looks for). */
    @TestVisible
    private static String newConversationRef() {
        for (Integer i = 0; i < 5; i++) {
            String ref = 'QB-' + String.valueOf(100000 + Math.mod(Math.abs(Crypto.getRandomInteger()), 900000));
            if ([SELECT COUNT() FROM Candidate_Communication__c WHERE Conversation_Ref__c = :ref] == 0) {
                return ref;
            }
        }
        return 'QB-' + String.valueOf(Datetime.now().getTime());
    }

    /** Marks the sent email's log row as the conversation root that candidate email replies attach to. */
    private static void markConversationRoot(Id logId, String convRef, Boolean sent) {
        try {
            update new Candidate_Communication__c(
                Id = logId,
                Conversation_Ref__c = convRef,
                Direction__c = 'Outbound',
                Source__c = 'Recruiter Console',
                Responsible_Recruiter__c = UserInfo.getUserId(),
                Conversation_Status__c = sent ? 'Waiting for Candidate' : 'Failed'
            );
        } catch (Exception e) {
            UtilityClass.createElog(e, 'CandidateCommunicationController', 'markConversationRoot');
        }
    }

    private static Candidate_Communication__c insertCommunicationLog(
        Id accountId,
        String channel,
        String recipient,
        String subject,
        String body,
        String templateName,
        String status,
        String providerMsgId,
        String errorMessage,
        String providerRef,
        String submissionKey,
        String attachmentIds
    ) {
        Candidate_Communication__c logRec = new Candidate_Communication__c(
            Candidate_Account__c = accountId,
            Channel__c = channel,
            Recipient__c = recipient != null ? recipient.left(255) : null,
            Subject__c = subject != null ? subject.left(255) : null,
            Message_Body__c = body != null ? body.left(32768) : null,
            Template_Name__c = templateName != null ? templateName.left(255) : null,
            Sender__c = UserInfo.getUserId(),
            Sent_Date__c = Datetime.now(),
            Delivery_Status__c = status,
            Provider_Message_Id__c = providerMsgId != null ? providerMsgId.left(255) : null,
            Error_Message__c = errorMessage != null ? errorMessage.left(32768) : null,
            External_Provider_Reference__c = providerRef != null ? providerRef.left(32768) : null,
            Client_Submission_Key__c = submissionKey != null ? submissionKey.left(100) : null,
            Attachment_Document_Ids__c = attachmentIds != null ? attachmentIds.left(255) : null
        );
        Database.insert(logRec, AccessLevel.USER_MODE);
        return logRec;
    }

    private static HistoryItem toHistoryItem(Candidate_Communication__c rec) {
        HistoryItem item = new HistoryItem();
        item.id = rec.Id;
        item.name = rec.Name;
        item.channel = rec.Channel__c;
        item.recipient = rec.Recipient__c;
        item.subject = rec.Subject__c;
        item.body = rec.Message_Body__c;
        item.preview = String.isNotBlank(rec.Message_Body__c)
            ? (rec.Message_Body__c.length() > 140 ? rec.Message_Body__c.left(140) + '...' : rec.Message_Body__c)
            : '';
        item.templateName = rec.Template_Name__c;
        item.senderName = rec.Sender__r != null ? rec.Sender__r.Name : UserInfo.getName();
        item.sentDate = rec.Sent_Date__c != null ? rec.Sent_Date__c : rec.CreatedDate;
        item.sentDateFormatted = item.sentDate != null ? item.sentDate.format('dd MMM yyyy, h:mm a') : '';
        item.status = rec.Delivery_Status__c;
        item.providerMessageId = rec.Provider_Message_Id__c;
        item.errorMessage = rec.Error_Message__c;
        item.attachmentIds = rec.Attachment_Document_Ids__c;
        return item;
    }

    private static EmailRequestPayload parseEmailPayload(String payloadJson) {
        if (String.isBlank(payloadJson)) throw auraError('Invalid email payload.');
        try {
            return (EmailRequestPayload) JSON.deserialize(payloadJson, EmailRequestPayload.class);
        } catch (Exception e) {
            throw auraError('Invalid email request format.');
        }
    }

    private static WhatsAppRequestPayload parseWhatsAppPayload(String payloadJson) {
        if (String.isBlank(payloadJson)) throw auraError('Invalid WhatsApp payload.');
        try {
            return (WhatsAppRequestPayload) JSON.deserialize(payloadJson, WhatsAppRequestPayload.class);
        } catch (Exception e) {
            throw auraError('Invalid WhatsApp request format.');
        }
    }

    private static String extractFirstName(String fullName) {
        if (String.isBlank(fullName)) return '';
        String trimmed = fullName.trim();
        return trimmed.contains(' ') ? trimmed.substringBefore(' ') : trimmed;
    }

    private static String buildAvailabilitySummary(
        Boolean hasEmail,
        Boolean emailOptedOut,
        Boolean hasPhone,
        Boolean whatsappOptedIn
    ) {
        List<String> parts = new List<String>();
        if (emailOptedOut) parts.add('Email Opted Out');
        else if (hasEmail) parts.add('Email Ready');
        else parts.add('Email Missing');

        if (!hasPhone) parts.add('WhatsApp Number Invalid/Missing');
        else if (!whatsappOptedIn) parts.add('WhatsApp Opt-In Required');
        else parts.add('WhatsApp Ready');

        return String.join(parts, ' • ');
    }

    private static AuraHandledException auraError(String msg) {
        AuraHandledException ex = new AuraHandledException(msg);
        ex.setMessage(msg);
        return ex;
    }
}