/**
 * Isolated Email sending and template adapter for the Candidate Communication Center.
 * Uses native Salesforce Messaging.SingleEmailMessage without modifying any existing
 * inbound email intake (parseEmail) or document email services.
 */
public with sharing class CandidateEmailService {

    public static final Integer MAX_ATTACHMENTS = 5;
    public static final Long MAX_TOTAL_ATTACHMENT_BYTES = 10485760L; // 10 MB

    public class TemplateDefinition {
        @AuraEnabled public String key;
        @AuraEnabled public String label;
        @AuraEnabled public String subject;
        @AuraEnabled public String body;

        public TemplateDefinition(String key, String label, String subject, String body) {
            this.key = key;
            this.label = label;
            this.subject = subject;
            this.body = body;
        }
    }

    public class EmailSendRequest {
        public Id accountId;
        public String recipientEmail;
        public String subject;
        public String body;
        public String replyToEmail;
        public String senderDisplayName;
        public List<Id> contentDocumentIds;
    }

    public class EmailSendResult {
        public Boolean success = false;
        public String status = 'Failed';
        public String errorMessage;
        public String providerReference;
    }

    /** Returns the recruiter email outreach templates with supported merge placeholders. */
    public static List<TemplateDefinition> getEmailTemplates() {
        return new List<TemplateDefinition>{
            new TemplateDefinition(
                'interview_invitation',
                'Interview Invitation',
                'Interview Invitation: {!Job_Role} at {!Company_Name}',
                'Dear {!First_Name},\n\nThank you for your interest in the {!Job_Role} opportunity with {!Company_Name}. We would like to invite you for an interview.\n\nInterview Details:\n- Date: {!Interview_Date}\n- Time: {!Interview_Time}\n- Location / Mode: {!Interview_Location}\n\nPlease reply to confirm your availability.\n\nBest regards,\n{!Recruiter_Name}\n{!Recruiter_Email}'
            ),
            new TemplateDefinition(
                'interview_confirmation',
                'Interview Confirmation',
                'Interview Confirmed: {!Job_Role} on {!Interview_Date}',
                'Dear {!First_Name},\n\nThis is to confirm your interview for the {!Job_Role} position with {!Company_Name}.\n\n- Date: {!Interview_Date}\n- Time: {!Interview_Time}\n- Location / Mode: {!Interview_Location}\n\nPlease reach out if you need any assistance before the session.\n\nBest regards,\n{!Recruiter_Name}\n{!Recruiter_Email}'
            ),
            new TemplateDefinition(
                'interview_reminder',
                'Interview Reminder',
                'Reminder: Upcoming Interview for {!Job_Role} on {!Interview_Date}',
                'Dear {!First_Name},\n\nThis is a friendly reminder regarding your scheduled interview for {!Job_Role} at {!Company_Name}.\n\n- Date: {!Interview_Date}\n- Time: {!Interview_Time}\n- Location / Mode: {!Interview_Location}\n\nWe look forward to speaking with you.\n\nBest regards,\n{!Recruiter_Name}\n{!Recruiter_Email}'
            ),
            new TemplateDefinition(
                'resume_received',
                'Resume Received',
                'We Received Your Profile - {!Candidate_Name}',
                'Dear {!First_Name},\n\nThank you for sharing your resume with us. Our recruiting team is currently reviewing your background and will get back to you regarding matching opportunities.\n\nBest regards,\n{!Recruiter_Name}\n{!Recruiter_Email}'
            ),
            new TemplateDefinition(
                'job_opportunity',
                'Job Opportunity',
                'Exciting Opportunity: {!Job_Role} at {!Company_Name}',
                'Dear {!First_Name},\n\nWe came across your profile and think you could be a great fit for the {!Job_Role} role with {!Company_Name}.\n\nPlease let us know if you would like to explore this opportunity further and share your availability for a quick call.\n\nBest regards,\n{!Recruiter_Name}\n{!Recruiter_Email}'
            ),
            new TemplateDefinition(
                'profile_shortlisted',
                'Profile Shortlisted',
                'Good News: Your Profile Has Been Shortlisted for {!Job_Role}',
                'Dear {!First_Name},\n\nWe are pleased to let you know that your profile has been shortlisted for the {!Job_Role} position at {!Company_Name}.\n\nOur team will share the next steps shortly.\n\nBest regards,\n{!Recruiter_Name}\n{!Recruiter_Email}'
            ),
            new TemplateDefinition(
                'additional_info_required',
                'Additional Information Required',
                'Additional Information Needed for Your Application - {!Job_Role}',
                'Dear {!First_Name},\n\nTo proceed further with your application for {!Job_Role} at {!Company_Name}, could you please share the additional details/documents requested below?\n\n[Specify requested details here]\n\nThank you,\n{!Recruiter_Name}\n{!Recruiter_Email}'
            ),
            new TemplateDefinition(
                'interview_feedback',
                'Interview Feedback',
                'Update Following Your Interview for {!Job_Role}',
                'Dear {!First_Name},\n\nThank you for taking the time to interview for the {!Job_Role} role with {!Company_Name}. Here is an update from our panel regarding your discussion.\n\n[Enter feedback / next steps here]\n\nBest regards,\n{!Recruiter_Name}\n{!Recruiter_Email}'
            ),
            new TemplateDefinition(
                'application_update',
                'Application Update',
                'Application Status Update - {!Job_Role}',
                'Dear {!First_Name},\n\nWe are writing to share an update on your application for the {!Job_Role} opportunity with {!Company_Name}.\n\n[Enter current application update here]\n\nBest regards,\n{!Recruiter_Name}\n{!Recruiter_Email}'
            ),
            new TemplateDefinition(
                'custom_message',
                'Custom Message',
                'Regarding Your Candidacy - {!Candidate_Name}',
                'Dear {!First_Name},\n\n\n\nBest regards,\n{!Recruiter_Name}\n{!Recruiter_Email}'
            )
        };
    }

    /** Resolves supported {!Merge_Field} tokens using only actual verified values (never inventing data). */
    public static String resolveMergeFields(String rawText, Map<String, String> values) {
        if (String.isBlank(rawText) || values == null || values.isEmpty()) {
            return rawText;
        }
        String output = rawText;
        for (String key : values.keySet()) {
            String token = '{!' + key + '}';
            String val = values.get(key);
            if (String.isNotBlank(val) && output.contains(token)) {
                output = output.replace(token, val);
            }
        }
        return output;
    }

    /** Finds any unresolved {!Token} placeholders remaining in subject or body. */
    public static List<String> findUnresolvedTokens(String subject, String body) {
        Set<String> unresolved = new Set<String>();
        Pattern p = Pattern.compile('\\{!([A-Za-z0-9_]+)\\}');
        for (String text : new List<String>{ subject, body }) {
            if (String.isBlank(text)) continue;
            Matcher m = p.matcher(text);
            while (m.find()) {
                unresolved.add(m.group(1));
            }
        }
        return new List<String>(unresolved);
    }

    /** Sends an email via Salesforce Messaging.sendEmail and verifies attachments belong to the Account or User. */
    public static EmailSendResult sendCandidateEmail(EmailSendRequest req) {
        EmailSendResult res = new EmailSendResult();
        if (req == null) {
            res.errorMessage = 'Email request cannot be empty.';
            return res;
        }
        String normalized = AiJson.normalizeEmail(req.recipientEmail);
        if (normalized == null) {
            res.errorMessage = 'A valid candidate email address is required.';
            return res;
        }
        if (String.isBlank(req.subject) || String.isBlank(req.body)) {
            res.errorMessage = 'Subject and message body are required.';
            return res;
        }

        List<Messaging.EmailFileAttachment> attachments = new List<Messaging.EmailFileAttachment>();
        if (req.contentDocumentIds != null && !req.contentDocumentIds.isEmpty()) {
            if (req.contentDocumentIds.size() > MAX_ATTACHMENTS) {
                res.errorMessage = 'You can attach at most ' + MAX_ATTACHMENTS + ' files per email.';
                return res;
            }
            Set<Id> docIds = new Set<Id>(req.contentDocumentIds);
            Set<Id> linkedDocIds = new Set<Id>();
            for (ContentDocumentLink cdl : [
                SELECT ContentDocumentId
                FROM ContentDocumentLink
                WHERE LinkedEntityId = :req.accountId
                  AND ContentDocumentId IN :docIds
                WITH USER_MODE
            ]) {
                linkedDocIds.add(cdl.ContentDocumentId);
            }
            if (linkedDocIds.size() != docIds.size()) {
                // Also allow files owned by the running user directly (e.g., freshly uploaded)
                for (ContentDocument cd : [
                    SELECT Id
                    FROM ContentDocument
                    WHERE Id IN :docIds
                      AND OwnerId = :UserInfo.getUserId()
                    WITH USER_MODE
                ]) {
                    linkedDocIds.add(cd.Id);
                }
            }
            if (linkedDocIds.size() != docIds.size()) {
                res.errorMessage = 'One or more selected attachments are not accessible on this candidate record.';
                return res;
            }

            Long totalBytes = 0;
            for (ContentVersion cv : [
                SELECT Id, Title, FileExtension, PathOnClient, VersionData, ContentSize
                FROM ContentVersion
                WHERE ContentDocumentId IN :linkedDocIds
                  AND IsLatest = true
                WITH USER_MODE
            ]) {
                totalBytes += (cv.ContentSize != null ? cv.ContentSize : 0);
                if (totalBytes > MAX_TOTAL_ATTACHMENT_BYTES) {
                    res.errorMessage = 'Total attachment size exceeds the 10 MB limit.';
                    return res;
                }
                Messaging.EmailFileAttachment att = new Messaging.EmailFileAttachment();
                String fileName = String.isNotBlank(cv.PathOnClient)
                    ? cv.PathOnClient
                    : (cv.Title + (String.isNotBlank(cv.FileExtension) ? '.' + cv.FileExtension : ''));
                att.setFileName(fileName);
                att.setBody(cv.VersionData);
                attachments.add(att);
            }
        }

        Messaging.SingleEmailMessage mail = new Messaging.SingleEmailMessage();
        mail.setToAddresses(new List<String>{ normalized });
        mail.setSubject(req.subject.trim());

        String escapedHtml = '<div style="font-family: Arial, sans-serif; font-size: 14px; line-height: 1.5; color: #1f2937;">'
            + req.body.escapeHtml4().replace('\n', '<br/>')
            + '</div>';
        mail.setHtmlBody(escapedHtml);
        mail.setPlainTextBody(req.body);
        mail.setUseSignature(false);

        if (String.isNotBlank(req.replyToEmail)) {
            mail.setReplyTo(req.replyToEmail);
        }
        if (String.isNotBlank(req.senderDisplayName)) {
            mail.setSenderDisplayName(req.senderDisplayName);
        }
        if (!attachments.isEmpty()) {
            mail.setFileAttachments(attachments);
        }

        try {
            Messaging.SendEmailResult[] results = Messaging.sendEmail(new List<Messaging.SingleEmailMessage>{ mail }, false);
            if (results != null && !results.isEmpty() && results[0].isSuccess()) {
                res.success = true;
                res.status = 'Sent';
                res.providerReference = 'Salesforce Messaging.SingleEmailMessage accepted for ' + normalized;
            } else {
                String err = 'Email send failed.';
                if (results != null && !results.isEmpty() && results[0].getErrors() != null && !results[0].getErrors().isEmpty()) {
                    Messaging.SendEmailError se = results[0].getErrors()[0];
                    err = se.getStatusCode() + ': ' + se.getMessage();
                }
                res.status = 'Failed';
                res.errorMessage = err;
            }
        } catch (Exception e) {
            res.status = 'Failed';
            res.errorMessage = e.getMessage();
            UtilityClass.createElog(e, 'CandidateEmailService', 'sendCandidateEmail');
        }
        return res;
    }
}