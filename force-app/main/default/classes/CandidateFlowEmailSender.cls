/**
 * Flow action "Send Candidate Email (replies captured)" (17-12-2026).
 * Used by the Shortlist and Interview Flows instead of the standard Send Email action, so a candidate's
 * email reply is captured on the record's Chatter:
 *  - adds a conversation reference such as [QB-482913] to the subject,
 *  - sets Reply-To to the "Candidate_Replies" email service (ConnectInboundEmailHandler logs the reply),
 *  - logs the sent email as a Candidate_Communication__c conversation root and as an email activity.
 * Without an active Candidate_Replies service it sends exactly like before: same subject, Reply-To = the sender.
 * Errors are thrown so the calling Flow's fault path handles them, as with the standard action.
 */
public without sharing class CandidateFlowEmailSender {

    public class SendException extends Exception {}

    public class Request {
        @InvocableVariable(label='Candidate Account Id' required=true)
        public Id accountId;
        @InvocableVariable(label='Recipient Email' required=true)
        public String recipientEmail;
        @InvocableVariable(label='Subject' required=true)
        public String subject;
        @InvocableVariable(label='HTML Body' required=true)
        public String htmlBody;
        @InvocableVariable(label='Template Name (for the log)')
        public String templateName;
        @InvocableVariable(label='Chatter Post Id to thread replies under (optional)')
        public String chatterThreadId;
    }

    public class Result {
        @InvocableVariable(label='Conversation Reference')
        public String conversationRef;
    }

    @TestVisible private static String testReplyAddressOverride;
    @TestVisible private static Integer emailsSentInTest = 0;

    @InvocableMethod(label='Send Candidate Email (replies captured)' description='Sends the email with a [QB-] reference and Reply-To set to the Candidate_Replies service, and logs it as a conversation.' category='Candidate Communication')
    public static List<Result> send(List<Request> requests) {
        String replyAddress = replyAddress();
        List<Messaging.SingleEmailMessage> mails = new List<Messaging.SingleEmailMessage>();
        List<Result> results = new List<Result>();
        List<String> refs = new List<String>();
        List<String> subjects = new List<String>();
        Set<String> usedRefs = new Set<String>();

        for (Request r : requests) {
            String to = r.recipientEmail == null ? null : r.recipientEmail.trim().toLowerCase();
            if (String.isBlank(to) || String.isBlank(r.subject) || String.isBlank(r.htmlBody) || r.accountId == null) {
                throw new SendException('Candidate email not sent: account, recipient, subject and body are required.');
            }
            String ref = replyAddress == null ? null : newRef(usedRefs);
            String subject = ref == null ? r.subject.trim() : (r.subject.trim() + ' [' + ref + ']');

            Messaging.SingleEmailMessage m = new Messaging.SingleEmailMessage();
            m.setToAddresses(new List<String>{ to });
            m.setSubject(subject);
            m.setHtmlBody(r.htmlBody);
            m.setReplyTo(replyAddress != null ? replyAddress : UserInfo.getUserEmail());
            m.setSenderDisplayName(UserInfo.getName());
            m.setSaveAsActivity(false);
            mails.add(m);
            refs.add(ref);
            subjects.add(subject);
            Result res = new Result();
            res.conversationRef = ref;
            results.add(res);
        }

        if (Test.isRunningTest()) {
            emailsSentInTest += mails.size();
        } else {
            for (Messaging.SendEmailResult sr : Messaging.sendEmail(mails, true)) {
                if (!sr.isSuccess()) throw new SendException(sr.getErrors()[0].getMessage());
            }
        }

        List<Candidate_Communication__c> logs = new List<Candidate_Communication__c>();
        List<EmailMessage> activities = new List<EmailMessage>();
        for (Integer i = 0; i < requests.size(); i++) {
            Request r = requests[i];
            String to = r.recipientEmail.trim().toLowerCase();
            logs.add(new Candidate_Communication__c(
                Candidate_Account__c = r.accountId,
                Channel__c = 'Email',
                Direction__c = 'Outbound',
                Source__c = 'Recruiter Console',
                Recipient__c = to.left(255),
                Subject__c = subjects[i].left(255),
                Message_Body__c = r.htmlBody.stripHtmlTags().left(32768),
                Template_Name__c = r.templateName == null ? null : r.templateName.left(255),
                Sender__c = UserInfo.getUserId(),
                Responsible_Recruiter__c = UserInfo.getUserId(),
                Sent_Date__c = Datetime.now(),
                Delivery_Status__c = 'Sent',
                Conversation_Ref__c = refs[i],
                Conversation_Status__c = refs[i] == null ? 'Sent' : 'Waiting for Candidate'
            ));
            activities.add(new EmailMessage(
                RelatedToId = r.accountId,
                ToAddress = to,
                FromAddress = UserInfo.getUserEmail(),
                FromName = UserInfo.getName(),
                Subject = subjects[i].left(3000),
                HtmlBody = r.htmlBody,
                Incoming = false,
                Status = '3',
                MessageDate = Datetime.now()
            ));
        }
        // The email is already sent: a logging problem must not fail the Flow, so it is only recorded.
        logSafely(logs, 'log conversation');
        logSafely(activities, 'log email activity');

        // 17-12-2026: Chatter thread for the replies - under the Flow's own post when given, else a new "[Email sent]" post.
        Map<Id, String> threadByRoot = new Map<Id, String>();
        for (Integer i = 0; i < requests.size(); i++) {
            if (logs[i].Id == null) continue;
            if (String.isNotBlank(requests[i].chatterThreadId)) {
                threadByRoot.put(logs[i].Id, requests[i].chatterThreadId);
            } else {
                CandidateChatterThread.start(requests[i].accountId, logs[i].Id, logs[i].Recipient__c, subjects[i], logs[i].Message_Body__c);
            }
        }
        CandidateChatterThread.linkAll(threadByRoot);
        return results;
    }

    private static void logSafely(List<SObject> recs, String step) {
        for (Database.SaveResult sr : Database.insert(recs, false)) {
            if (!sr.isSuccess()) {
                UtilityClass.createElog(new SendException(sr.getErrors()[0].getMessage()), 'CandidateFlowEmailSender', step);
            }
        }
    }

    private static String replyAddress() {
        if (Test.isRunningTest() && testReplyAddressOverride != null) {
            return testReplyAddressOverride == 'none' ? null : testReplyAddressOverride;
        }
        for (EmailServicesAddress a : [
            SELECT LocalPart, EmailDomainName FROM EmailServicesAddress
            WHERE IsActive = true AND Function.FunctionName = 'Candidate_Replies' AND Function.IsActive = true
            LIMIT 1
        ]) {
            return a.LocalPart + '@' + a.EmailDomainName;
        }
        return null;
    }

    /** A new, unused reference such as QB-482913 (the format ConnectInboundEmailHandler looks for). */
    private static String newRef(Set<String> used) {
        for (Integer i = 0; i < 5; i++) {
            String ref = 'QB-' + String.valueOf(100000 + Math.mod(Math.abs(Crypto.getRandomInteger()), 900000));
            if (!used.contains(ref) && [SELECT COUNT() FROM Candidate_Communication__c WHERE Conversation_Ref__c = :ref] == 0) {
                used.add(ref);
                return ref;
            }
        }
        String ref = 'QB-' + String.valueOf(Datetime.now().getTime()) + used.size();
        used.add(ref);
        return ref;
    }
}