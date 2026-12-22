/**
 * Voice-to-Action & Humanoid Conversational Assistant for WhatsApp audio voice notes.
 * Transcribes WhatsApp voice notes (.ogg / .opus / .mp3 / .m4a / .wav) via Groq Whisper
 * and routes natural spoken requests (Create / Update / Delete Resume or JD, pending follow-ups,
 * or conversational chat) via Groq LLM without requiring "Hi" / "Hey" or rigid commands.
 */
public without sharing class WhatsAppVoiceService {

    public static final String WHISPER_ENDPOINT = 'callout:Groq_API/openai/v1/audio/transcriptions';
    public static final String CHAT_ENDPOINT    = 'callout:Groq_API/openai/v1/chat/completions';
    public static final String CHAT_MODEL       = 'openai/gpt-oss-120b';

    @TestVisible private static String mockTranscript;
    @TestVisible private static String mockIntentJson;

    public class VoiceAnalysis {
        public String transcript;
        public String intent;         // create_resume | create_jd | update_candidate | update_jd | delete_record | confirm_delete | cancel_delete | chat
        public String humanReply;
        public String targetName;
        public String targetType;     // Resume | Job Description
        public Map<String, Object> candidateData;
        public Map<String, Object> jobData;
        public Map<String, Object> updateFields;
        public Map<String, Object> querySpec;
    }

    /** Returns true when the filename represents a WhatsApp voice note / audio recording. */
    public static Boolean isVoiceFileName(String fileName) {
        if (String.isBlank(fileName)) return false;
        String lower = fileName.trim().toLowerCase();
        return lower.startsWith('whatsappvoice.')
            || lower.endsWith('.ogg') || lower.endsWith('.opus')
            || lower.endsWith('.m4a') || lower.endsWith('.mp3')
            || lower.endsWith('.amr') || lower.endsWith('.aac');
    }

    /** Callout 1: Transcribe WhatsApp voice note audio bytes using Groq Whisper (supports .ogg/.opus natively). */
    public static String transcribeAudio(Blob audioBlob, String fileName, String mimeType) {
        if (Test.isRunningTest() && mockTranscript != null) return mockTranscript;
        if (audioBlob == null || audioBlob.size() == 0) {
            throw new CalloutException('Voice note audio is empty.');
        }
        Transcript_Setting__c cfg = Transcript_Setting__c.getOrgDefaults();
        String endpoint = (cfg != null && String.isNotBlank(cfg.Endpoint_Url__c)) ? cfg.Endpoint_Url__c.trim() : WHISPER_ENDPOINT;
        if (endpoint.startsWithIgnoreCase('https://api.groq.com')) {
            endpoint = 'callout:Groq_API' + endpoint.substring('https://api.groq.com'.length());
        }
        String model = (cfg != null && String.isNotBlank(cfg.Model_Name__c)) ? cfg.Model_Name__c.trim() : InterviewTranscriptService.DEFAULT_WHISPER_MODEL;

        String safeFile = String.isBlank(fileName) ? 'voice.ogg' : fileName.replaceAll('[^A-Za-z0-9._-]', '_');
        String contentType = String.isNotBlank(mimeType) ? mimeType.substringBefore(';').trim() : 'audio/ogg';
        String boundary = '----QbayVoiceBoundary' + String.valueOf(Crypto.getRandomInteger()).replace('-', '');

        String headerPart =
            '--' + boundary + '\r\n'
            + 'Content-Disposition: form-data; name="model"\r\n\r\n'
            + model + '\r\n'
            + '--' + boundary + '\r\n'
            + 'Content-Disposition: form-data; name="response_format"\r\n\r\n'
            + 'json\r\n'
            + '--' + boundary + '\r\n'
            + 'Content-Disposition: form-data; name="prompt"\r\n\r\n'
            + 'Salesforce recruiting voice assistant command: candidate name, email, phone, LinkedIn, skills, experience, company, job description, create, update, or delete.\r\n'
            + '--' + boundary + '\r\n'
            + 'Content-Disposition: form-data; name="file"; filename="' + safeFile + '"\r\n'
            + 'Content-Type: ' + contentType + '\r\n\r\n';
        String footerPart = '\r\n--' + boundary + '--\r\n';

        Blob bodyBlob = EncodingUtil.convertFromHex(
            EncodingUtil.convertToHex(Blob.valueOf(headerPart))
            + EncodingUtil.convertToHex(audioBlob)
            + EncodingUtil.convertToHex(Blob.valueOf(footerPart))
        );

        HttpRequest req = new HttpRequest();
        req.setEndpoint(endpoint);
        req.setMethod('POST');
        req.setTimeout(120000);
        req.setHeader('Content-Type', 'multipart/form-data; boundary=' + boundary);
        req.setBodyAsBlob(bodyBlob);

        HttpResponse res = new Http().send(req);
        if (res.getStatusCode() < 200 || res.getStatusCode() >= 300) {
            throw new CalloutException('Voice transcription failed (' + res.getStatusCode() + '): ' + res.getBody());
        }
        Map<String, Object> parsed = (Map<String, Object>) JSON.deserializeUntyped(res.getBody());
        return parsed != null && parsed.get('text') != null ? String.valueOf(parsed.get('text')).trim() : '';
    }

    /** Callout 2: Understand spoken intent (Create/Update/Delete Resume or JD, or Chat) with humanoid reply. */
    public static VoiceAnalysis analyzeVoiceIntent(String transcript, String pendingStep) {
        VoiceAnalysis out = new VoiceAnalysis();
        out.transcript = transcript;
        if (String.isBlank(transcript)) {
            out.intent = 'chat';
            out.humanReply = 'I couldn\'t catch any words in that voice note — could you try sending it again?';
            return out;
        }

        String rawJson;
        if (Test.isRunningTest() && mockIntentJson != null) {
            rawJson = mockIntentJson;
        } else {
            String sysPrompt =
                'You are a warm, helpful, humanoid Salesforce recruiting assistant on WhatsApp. '
                + 'The user sent a voice message (no greeting required). Classify their intent and extract structured data.\n'
                + (String.isNotBlank(pendingStep) ? ('Current pending conversation step: ' + pendingStep + '.\n') : '')
                + 'Supported intents:\n'
                + '1. "create_resume": user wants to create/add a candidate/resume. Extract candidateData: '
                + '{"name":"","email":"","phone":"","linkedin":"","experience":"","currentLocation":"","currentCompany":"","designation":"","degree":"","summary":"","skills":[{"name":"","proficiency":"Intermediate","Category":"Technical"}]}\n'
                + '2. "create_jd": user wants to create/add a job description / requirement / opening. Extract jobData: '
                + '{"companyName":"","opportunityName":"","title":"","experience":"","ar":"1","preferredLocation":"","skillsRequired":"","responsibilities":"","qualifications":""}\n'
                + '3. "update_candidate": user wants to update an existing candidate (email, phone, linkedin, experience, currentLocation, currentCompany, designation, skills). Set targetName and updateFields.\n'
                + '4. "update_jd": user wants to update an existing job description / opportunity (experience, preferredLocation, skillsRequired, responsibilities, ar, stage). Set targetName and updateFields.\n'
                + '5. "delete_record": user wants to delete a candidate or job description. Set targetType ("Resume" or "Job Description" or "") and targetName.\n'
                + '6. "query_org": user wants to view, list, search, share, or get details of records in Salesforce (Opportunities like "Closed Won", "Open", Accounts, Candidates, Clients, or org summary counts). '
                + 'Extract querySpec: {"objectType":"Opportunity | Account | Candidate | Client | Summary","stageFilter":"Closed Won | Closed Lost | Open | <stage> | ","nameFilter":"","locationFilter":"","skillFilter":"","limit":15}.\n'
                + '7. "confirm_delete" / "cancel_delete": only when pendingStep is confirm_delete and user confirms or cancels.\n'
                + '8. "chat": greeting, question, or unclear request. Provide a friendly humanoid humanReply.\n\n'
                + 'Normalize spoken email ("at" -> "@", "dot" -> ".") and spoken LinkedIn URLs if mentioned. '
                + 'Write a brief, natural, warm humanReply (1-2 sentences, conversational like a real teammate). '
                + 'Return ONLY valid JSON with keys: intent, humanReply, targetType, targetName, candidateData, jobData, updateFields, querySpec.';

            HttpRequest req = new HttpRequest();
            req.setEndpoint(CHAT_ENDPOINT);
            req.setMethod('POST');
            req.setTimeout(120000);
            req.setHeader('Content-Type', 'application/json');
            req.setBody(JSON.serialize(new Map<String, Object>{
                'model' => CHAT_MODEL,
                'temperature' => 0,
                'response_format' => new Map<String, String>{ 'type' => 'json_object' },
                'messages' => new List<Map<String, String>>{
                    new Map<String, String>{ 'role' => 'system', 'content' => sysPrompt },
                    new Map<String, String>{ 'role' => 'user', 'content' => transcript }
                }
            }));
            HttpResponse res = new Http().send(req);
            if (res.getStatusCode() < 200 || res.getStatusCode() >= 300) {
                throw new CalloutException('Voice intent analysis failed (' + res.getStatusCode() + '): ' + res.getBody());
            }
            Map<String, Object> body = (Map<String, Object>) JSON.deserializeUntyped(res.getBody());
            List<Object> choices = body != null ? (List<Object>) body.get('choices') : null;
            Map<String, Object> msg = (choices != null && !choices.isEmpty())
                ? (Map<String, Object>) ((Map<String, Object>) choices[0]).get('message') : null;
            rawJson = msg != null && msg.get('content') != null ? String.valueOf(msg.get('content')) : '{}';
        }

        Map<String, Object> parsed = AiJson.parse(rawJson);
        if (parsed == null) {
            out.intent = 'chat';
            out.humanReply = 'I heard: "' + transcript.left(200) + '", but could you rephrase what you\'d like me to create, update, or delete?';
            return out;
        }
        out.intent = AiJson.str(parsed, 'intent');
        if (String.isBlank(out.intent)) out.intent = 'chat';
        out.humanReply = AiJson.str(parsed, 'humanReply');
        out.targetType = AiJson.str(parsed, 'targetType');
        out.targetName = AiJson.str(parsed, 'targetName');
        out.candidateData = AiJson.obj(parsed, 'candidateData');
        out.jobData = AiJson.obj(parsed, 'jobData');
        out.updateFields = AiJson.obj(parsed, 'updateFields');
        out.querySpec = AiJson.obj(parsed, 'querySpec');
        return out;
    }

    /** Executes DML & routing for an analyzed voice note, then enqueues the WhatsApp reply. */
    public static void executeVoiceAction(Service__c svc, VoiceAnalysis va, WhatsApp_Chat_Session__c sess) {
        String replyTo = svc.whatsappfrom__c;
        String digits = AiJson.digitsOnly(replyTo);
        String baseUrl = System.Url.getOrgDomainUrl().toExternalForm();
        String outboundText = null;
        String outboundButtons = null;

        svc.Email_Body__c = ('[Voice Transcript] ' + (va.transcript == null ? '' : va.transcript)).left(131000);
        svc.Acknowledged__c = true;

        Boolean hasActivePending = (sess != null
            && sess.Expires_At__c != null
            && sess.Expires_At__c > Datetime.now()
            && String.isNotBlank(sess.Pending_Service_Id__c)
            && String.isNotBlank(sess.Pending_Step__c));
        String pendingStep = hasActivePending ? sess.Pending_Step__c : null;
        Id pendingSvcId = hasActivePending ? (Id) sess.Pending_Service_Id__c : null;

        try {
            if (hasActivePending && (pendingStep == WhatsAppWebhook.STEP_CONTACT || pendingStep == WhatsAppWebhook.STEP_MISSING_DETAILS)) {
                Map<String, Object> src = va.candidateData != null ? va.candidateData : (va.updateFields != null ? va.updateFields : new Map<String, Object>());
                String spokenName = AiJson.str(src, 'name');
                String email = AiJson.normalizeEmail(AiJson.str(src, 'email'));
                String phone = AiJson.str(src, 'phone');
                String linkedIn = AiJson.str(src, 'linkedin');
                if (String.isBlank(spokenName) && (String.isNotBlank(email) || String.isNotBlank(phone) || String.isNotBlank(linkedIn))) {
                    svc.Detected_Type__c = IntakeController.TYPE_RESUME;
                    svc.Status__c = 'Completed';
                    svc.Status_Message__c = 'Voice follow-up applied to pending candidate.';
                    update svc;
                    EventBus.publish(new WhatsApp_Intake_Event__e(
                        Service_Id__c = String.valueOf(pendingSvcId),
                        Action__c = pendingStep,
                        Payload__c = JSON.serialize(new Map<String, Object>{
                            'email' => email,
                            'phone' => phone,
                            'linkedIn' => linkedIn,
                            'replyTo' => replyTo,
                            'digits' => digits
                        })
                    ));
                    return;
                }
            }
            if (hasActivePending && pendingStep == WhatsAppWebhook.STEP_COMPANY && va.intent == 'chat' && String.isNotBlank(va.transcript)) {
                svc.Detected_Type__c = IntakeController.TYPE_JD;
                svc.Status__c = 'Completed';
                svc.Status_Message__c = 'Voice company name applied to pending JD.';
                update svc;
                EventBus.publish(new WhatsApp_Intake_Event__e(
                    Service_Id__c = String.valueOf(pendingSvcId),
                    Action__c = WhatsAppWebhook.STEP_COMPANY,
                    Payload__c = JSON.serialize(new Map<String, Object>{
                        'client' => va.transcript.trim().left(120),
                        'replyTo' => replyTo,
                        'digits' => digits
                    })
                ));
                return;
            }
            if (hasActivePending && pendingStep == WhatsAppWebhook.STEP_VOICE_CONFIRM) {
                if (isAffirmativeVoice(va.transcript)) {
                    svc.Status__c = 'Completed';
                    svc.Detected_Type__c = 'Other';
                    svc.Status_Message__c = 'Confirmed pending voice action.';
                    update svc;
                    List<Service__c> pendList = [
                        SELECT Id, Name, Status__c, Detected_Type__c, Requested_Type__c, AI_Response__c, whatsappfrom__c
                        FROM Service__c WHERE Id = :pendingSvcId LIMIT 1
                    ];
                    if (!pendList.isEmpty()) {
                        executeConfirmedVoiceAction(pendList[0], sess);
                    }
                    return;
                }
                if (isNegativeVoice(va.transcript)) {
                    svc.Status__c = 'Completed';
                    svc.Detected_Type__c = 'Other';
                    svc.Status_Message__c = 'Cancelled pending voice action.';
                    update svc;
                    update new Service__c(Id = pendingSvcId, Status__c = 'Rejected', Acknowledged__c = true, Status_Message__c = 'Cancelled by sender on WhatsApp.');
                    if (digits != null) clearSession(sess, digits);
                    publishVoiceReply(svc.Id, replyTo, digits, 'Cancelled — nothing was changed in Salesforce.', null);
                    return;
                }
                List<Service__c> pendList = [
                    SELECT Id, Name, Status__c, Detected_Type__c, Requested_Type__c, AI_Response__c, whatsappfrom__c
                    FROM Service__c WHERE Id = :pendingSvcId LIMIT 1
                ];
                if (!pendList.isEmpty()) {
                    Service__c pendSvc = pendList[0];
                    VoiceAnalysis merged = mergeDraft(parseDraft(pendSvc.AI_Response__c), va);
                    pendSvc.AI_Response__c = JSON.serialize(merged).left(131000);
                    update pendSvc;
                    svc.Status__c = 'Completed';
                    svc.Detected_Type__c = 'Other';
                    svc.Status_Message__c = 'Updated voice confirmation preview.';
                    update svc;
                    if (digits != null) {
                        upsertSession(sess, digits, null, String.valueOf(pendSvc.Id), WhatsAppWebhook.STEP_VOICE_CONFIRM, Datetime.now().addMinutes(30));
                    }
                    publishVoiceReply(pendSvc.Id, replyTo, digits, buildConfirmationPreview(merged), WhatsAppWebhook.voiceConfirmButtonsJson());
                    return;
                }
            }
            if (va.intent == 'create_resume' || va.intent == 'create_jd' || va.intent == 'update_candidate' || va.intent == 'update_jd') {
                svc.Detected_Type__c = (va.intent == 'create_jd' || va.intent == 'update_jd')
                    ? IntakeController.TYPE_JD : IntakeController.TYPE_RESUME;
                svc.Status__c = IntakeProcessor.STATUS_NEEDS_REVIEW;
                svc.AI_Response__c = JSON.serialize(va).left(131000);
                svc.Status_Message__c = 'Awaiting WhatsApp voice confirmation.';
                update svc;
                if (digits != null) {
                    upsertSession(sess, digits, null, String.valueOf(svc.Id), WhatsAppWebhook.STEP_VOICE_CONFIRM, Datetime.now().addMinutes(30));
                }
                outboundText = buildConfirmationPreview(va);
                outboundButtons = WhatsAppWebhook.voiceConfirmButtonsJson();
            } else if (va.intent == 'delete_record') {
                Map<String, Object> promptRes = handleVoiceDeleteLookup(svc, va, sess, digits);
                outboundText = (String) promptRes.get('text');
                outboundButtons = (String) promptRes.get('buttons');
            } else if (va.intent == 'query_org') {
                outboundText = handleVoiceOrgQuery(svc, va, baseUrl);
            } else {
                svc.Status__c = 'Completed';
                svc.Detected_Type__c = 'Other';
                svc.Status_Message__c = 'Voice conversation handled.';
                update svc;
                outboundText = String.isNotBlank(va.humanReply)
                    ? va.humanReply
                    : 'I\'m here! Tell me anytime to create, update, or delete a Candidate resume or Job Description.';
            }
        } catch (Exception e) {
            UtilityClass.createElog(e, 'WhatsAppVoiceService', 'executeVoiceAction');
            svc.Status__c = 'Failed';
            svc.Status_Message__c = e.getMessage().left(32000);
            update svc;
            outboundText = 'Sorry, I ran into an issue with that request: ' + e.getMessage();
        }

        if (String.isNotBlank(outboundText) && String.isNotBlank(replyTo)) {
            publishVoiceReply(svc.Id, replyTo, digits, outboundText, outboundButtons);
        }
    }

    /** Executes the confirmed Create/Update action stored in Service__c.AI_Response__c. */
    public static void executeConfirmedVoiceAction(Service__c svc, WhatsApp_Chat_Session__c sess) {
        if (svc == null || String.isBlank(svc.AI_Response__c)) return;
        VoiceAnalysis va = parseDraft(svc.AI_Response__c);
        if (va == null || String.isBlank(va.intent)) return;

        String replyTo = svc.whatsappfrom__c;
        String digits = AiJson.digitsOnly(replyTo);
        String baseUrl = System.Url.getOrgDomainUrl().toExternalForm();
        String outboundText = null;
        String outboundButtons = null;

        try {
            if (va.intent == 'create_resume') {
                String resumeJson = buildResumeJson(va.candidateData);
                try {
                    CandidateCreationController.Result r = CandidateCreationController.process(resumeJson, null, svc.Id, true);
                    svc.Detected_Type__c = IntakeController.TYPE_RESUME;
                    svc.Account__c = r.primaryAccountId;
                    svc.Status__c = 'Completed';
                    svc.Status_Message__c = r.summary;
                    svc.AI_Response__c = resumeJson.left(131000);
                    update svc;

                    Set<Id> people = new Set<Id>();
                    for (Account a : r.accounts) if (a.Id != null) people.add(a.Id);
                    if (r.primaryAccountId != null) people.add(r.primaryAccountId);
                    if (!Test.isRunningTest()) JobMatchJob.enqueueCandidates(people);

                    Account acc = r.primaryAccountId != null
                        ? [SELECT Id, Name, Personal_Email__c, Phone, LinkedIn__c FROM Account WHERE Id = :r.primaryAccountId LIMIT 1]
                        : null;
                    String link = acc != null ? (baseUrl + '/' + acc.Id) : '';
                    String intro = String.isNotBlank(va.humanReply) ? va.humanReply : ('All set! I\'ve saved *' + (acc != null ? acc.Name : 'the candidate') + '*.');
                    outboundText = intro + (String.isNotBlank(link) ? ('\n' + link) : '');
                    if (acc != null && String.isBlank(acc.LinkedIn__c) && digits != null) {
                        upsertSession(sess, digits, null, String.valueOf(svc.Id), 'missing_details', Datetime.now().addMinutes(15));
                        outboundText += '\n\nBy the way, I didn\'t catch their *LinkedIn URL* — feel free to send it by voice or text, or tap *Done*.';
                        outboundButtons = WhatsAppWebhook.doneButtonJson();
                    } else if (digits != null) {
                        clearSession(sess, digits);
                    }
                } catch (IntakeProcessor.NeedsReviewException nr) {
                    svc.Detected_Type__c = IntakeController.TYPE_RESUME;
                    svc.Status__c = IntakeProcessor.STATUS_NEEDS_REVIEW;
                    svc.AI_Response__c = resumeJson.left(131000);
                    svc.Status_Message__c = nr.getMessage();
                    update svc;
                    if (digits != null) {
                        upsertSession(sess, digits, null, String.valueOf(svc.Id), WhatsAppWebhook.STEP_CONTACT, Datetime.now().addHours(2));
                    }
                    String nm = String.isNotBlank(nr.candidateName) ? nr.candidateName : 'this candidate';
                    outboundText = 'Got it! I heard *' + nm + '*\'s details, just need an *email, phone number, or LinkedIn URL* to save the profile. Feel free to send a quick voice note or text with it!';
                }
            } else if (va.intent == 'create_jd') {
                String jdJson = buildJdJson(va.jobData);
                try {
                    JobDescriptionCreationController.Result r = JobDescriptionCreationController.process(jdJson, svc.Id, true);
                    svc.Detected_Type__c = IntakeController.TYPE_JD;
                    svc.Account__c = r.accountId;
                    svc.Opportunity__c = r.opportunityId;
                    svc.Job_Description__c = r.jobDescriptionId;
                    svc.Status__c = 'Completed';
                    svc.Status_Message__c = r.summary;
                    svc.AI_Response__c = jdJson.left(131000);
                    update svc;
                    if (digits != null) clearSession(sess, digits);

                    String link = r.opportunityId != null ? (baseUrl + '/' + r.opportunityId) : '';
                    String intro = String.isNotBlank(va.humanReply) ? va.humanReply : 'Done! I\'ve created that Job Description for you.';
                    outboundText = intro + (String.isNotBlank(link) ? ('\n' + link) : '');
                } catch (IntakeProcessor.NeedsCompanyException nc) {
                    svc.Detected_Type__c = IntakeController.TYPE_JD;
                    svc.Requested_Type__c = IntakeController.TYPE_JD;
                    svc.Status__c = IntakeProcessor.STATUS_NEEDS_REVIEW;
                    svc.AI_Response__c = jdJson.left(131000);
                    svc.Status_Message__c = nc.getMessage();
                    update svc;
                    if (digits != null) {
                        upsertSession(sess, digits, null, String.valueOf(svc.Id), 'jd_company', Datetime.now().addHours(2));
                    }
                    outboundText = 'I\'ve got the job details ready! Which *client / company name* is this role for?';
                } catch (IntakeProcessor.RejectException rej) {
                    if (rej.getMessage().contains('No company name')) {
                        svc.Detected_Type__c = IntakeController.TYPE_JD;
                        svc.Requested_Type__c = IntakeController.TYPE_JD;
                        svc.Status__c = IntakeProcessor.STATUS_NEEDS_REVIEW;
                        svc.AI_Response__c = jdJson.left(131000);
                        svc.Status_Message__c = rej.getMessage();
                        update svc;
                        if (digits != null) {
                            upsertSession(sess, digits, null, String.valueOf(svc.Id), 'jd_company', Datetime.now().addHours(2));
                        }
                        outboundText = 'I\'ve got the job details ready! Which *client / company name* is this role for?';
                    } else {
                        svc.Status__c = 'Rejected';
                        svc.Status_Message__c = rej.getMessage();
                        update svc;
                        outboundText = rej.getMessage();
                    }
                }
            } else if (va.intent == 'update_candidate') {
                if (digits != null) clearSession(sess, digits);
                outboundText = handleVoiceUpdateCandidate(svc, va, baseUrl);
            } else if (va.intent == 'update_jd') {
                if (digits != null) clearSession(sess, digits);
                outboundText = handleVoiceUpdateJd(svc, va, baseUrl);
            }
        } catch (Exception e) {
            UtilityClass.createElog(e, 'WhatsAppVoiceService', 'executeConfirmedVoiceAction');
            svc.Status__c = 'Failed';
            svc.Status_Message__c = e.getMessage().left(32000);
            update svc;
            outboundText = 'Sorry, I ran into an issue with that request: ' + e.getMessage();
        }

        if (String.isNotBlank(outboundText) && String.isNotBlank(replyTo)) {
            publishVoiceReply(svc.Id, replyTo, digits, outboundText, outboundButtons);
        }
    }

    public static String buildConfirmationPreview(VoiceAnalysis va) {
        if (va == null) return 'Please confirm to proceed.';
        List<String> lines = new List<String>{ 'Here\'s what I heard — please confirm before I update Salesforce:', '' };
        if (va.intent == 'create_resume') {
            lines.add('• *Action:* Create / Update Candidate');
            addMapLines(lines, va.candidateData, new List<String>{ 'name', 'email', 'phone', 'linkedin', 'experience', 'currentLocation', 'currentCompany', 'designation' });
        } else if (va.intent == 'create_jd') {
            lines.add('• *Action:* Create Job Description');
            addMapLines(lines, va.jobData, new List<String>{ 'companyName', 'opportunityName', 'title', 'experience', 'preferredLocation', 'skillsRequired', 'ar' });
        } else if (va.intent == 'update_candidate') {
            lines.add('• *Action:* Update Candidate' + (String.isNotBlank(va.targetName) ? (' (' + va.targetName + ')') : ''));
            addMapLines(lines, va.updateFields, new List<String>{ 'email', 'phone', 'linkedin', 'experience', 'currentLocation', 'currentCompany', 'designation' });
        } else if (va.intent == 'update_jd') {
            lines.add('• *Action:* Update Job Description' + (String.isNotBlank(va.targetName) ? (' (' + va.targetName + ')') : ''));
            addMapLines(lines, va.updateFields, new List<String>{ 'preferredLocation', 'skillsRequired', 'experience', 'ar' });
        }
        lines.add('');
        lines.add('Tap *Confirm* to save, *Cancel* to discard, or reply by voice/text to fix any detail.');
        return String.join(lines, '\n');
    }

    private static void addMapLines(List<String> lines, Map<String, Object> m, List<String> keys) {
        if (m == null) return;
        for (String k : keys) {
            String v = AiJson.str(m, k);
            if (String.isNotBlank(v)) {
                lines.add('• *' + k + ':* ' + v);
            }
        }
    }

    private static VoiceAnalysis parseDraft(String rawJson) {
        Map<String, Object> m = AiJson.parse(rawJson);
        if (m == null) return null;
        VoiceAnalysis va = new VoiceAnalysis();
        va.transcript = AiJson.str(m, 'transcript');
        va.intent = AiJson.str(m, 'intent');
        va.humanReply = AiJson.str(m, 'humanReply');
        va.targetType = AiJson.str(m, 'targetType');
        va.targetName = AiJson.str(m, 'targetName');
        va.candidateData = AiJson.obj(m, 'candidateData');
        va.jobData = AiJson.obj(m, 'jobData');
        va.updateFields = AiJson.obj(m, 'updateFields');
        return va;
    }

    private static VoiceAnalysis mergeDraft(VoiceAnalysis baseVa, VoiceAnalysis patchVa) {
        if (baseVa == null) return patchVa;
        if (patchVa == null) return baseVa;
        if (String.isNotBlank(patchVa.targetName)) baseVa.targetName = patchVa.targetName;
        mergeMaps(baseVa.candidateData, patchVa.candidateData);
        mergeMaps(baseVa.candidateData, patchVa.updateFields);
        mergeMaps(baseVa.jobData, patchVa.jobData);
        mergeMaps(baseVa.jobData, patchVa.updateFields);
        mergeMaps(baseVa.updateFields, patchVa.updateFields);
        mergeMaps(baseVa.updateFields, patchVa.candidateData);
        mergeMaps(baseVa.updateFields, patchVa.jobData);
        return baseVa;
    }

    private static void mergeMaps(Map<String, Object> dest, Map<String, Object> src) {
        if (dest == null || src == null) return;
        for (String k : src.keySet()) {
            Object v = src.get(k);
            if (v != null && String.isNotBlank(String.valueOf(v))) {
                dest.put(k, v);
            }
        }
    }

    private static Boolean isAffirmativeVoice(String txt) {
        if (String.isBlank(txt)) return false;
        String low = txt.toLowerCase().replaceAll('[!.?,]+$', '').normalizeSpace();
        return low == 'confirm' || low == 'yes' || low == 'ok' || low == 'okay' || low == 'proceed' || low == 'save' || low == 'yes confirm';
    }

    private static Boolean isNegativeVoice(String txt) {
        if (String.isBlank(txt)) return false;
        String low = txt.toLowerCase().replaceAll('[!.?,]+$', '').normalizeSpace();
        return low == 'cancel' || low == 'no' || low == 'nope' || low == 'stop' || low == 'discard';
    }

    private static void publishVoiceReply(Id svcId, String replyTo, String digits, String text, String buttons) {
        if (String.isBlank(text) || String.isBlank(replyTo)) return;
        EventBus.publish(new WhatsApp_Intake_Event__e(
            Service_Id__c = String.valueOf(svcId),
            Action__c = 'VoiceReply',
            Payload__c = JSON.serialize(new Map<String, Object>{
                'text' => text,
                'buttons' => buttons,
                'replyTo' => replyTo,
                'digits' => digits
            })
        ));
    }

    /** Applies a text correction to a pending voice_confirm draft and sends the updated preview. */
    public class PatchDraftQueueable implements Queueable, Database.AllowsCallouts {
        private Id serviceId;
        private String correctionText;
        private String replyTo;
        private String digits;

        public PatchDraftQueueable(Id serviceId, String correctionText, String replyTo, String digits) {
            this.serviceId = serviceId;
            this.correctionText = correctionText;
            this.replyTo = replyTo;
            this.digits = digits;
        }

        public void execute(QueueableContext ctx) {
            List<Service__c> svcs = [SELECT Id, AI_Response__c, whatsappfrom__c FROM Service__c WHERE Id = :serviceId LIMIT 1];
            if (svcs.isEmpty()) return;
            Service__c svc = svcs[0];
            VoiceAnalysis patchVa = analyzeVoiceIntent(correctionText, WhatsAppWebhook.STEP_VOICE_CONFIRM);
            VoiceAnalysis merged = mergeDraft(parseDraft(svc.AI_Response__c), patchVa);
            svc.AI_Response__c = JSON.serialize(merged).left(131000);
            update svc;
            publishVoiceReply(svc.Id, replyTo, digits, buildConfirmationPreview(merged), WhatsAppWebhook.voiceConfirmButtonsJson());
        }
    }

    private static String handleVoiceUpdateCandidate(Service__c svc, VoiceAnalysis va, String baseUrl) {
        String nameHint = String.isNotBlank(va.targetName) ? va.targetName.trim() : null;
        if (String.isBlank(nameHint) && va.updateFields != null) {
            nameHint = AiJson.str(va.updateFields, 'name');
        }
        Account target = findCandidateByName(nameHint);
        if (target == null) {
            svc.Status__c = 'Rejected';
            svc.Status_Message__c = 'Could not find a candidate matching "' + nameHint + '".';
            update svc;
            return 'I couldn\'t find a candidate named *' + (nameHint == null ? 'that' : nameHint) + '* in Salesforce. Could you share their full name or email?';
        }
        Map<String, Object> uf = va.updateFields != null ? va.updateFields : new Map<String, Object>();
        List<String> updatedLabels = new List<String>();

        String newEmail = AiJson.normalizeEmail(AiJson.str(uf, 'email'));
        if (newEmail != null) { target.Personal_Email__c = newEmail; updatedLabels.add('Email'); }
        String newPhone = AiJson.str(uf, 'phone');
        if (newPhone != null) {
            target.Phone = newPhone;
            target.Phone_Normalized__c = AiJson.digitsOnly(newPhone);
            updatedLabels.add('Phone');
        }
        String newLi = AiJson.str(uf, 'linkedin');
        if (newLi != null) {
            String normLi = AiJson.validatePersonalLinkedIn(newLi);
            if (normLi == null) {
                svc.Status__c = 'Rejected';
                svc.Status_Message__c = 'Invalid LinkedIn URL.';
                update svc;
                return 'That doesn\'t look like a valid personal LinkedIn profile URL (for example: https://www.linkedin.com/in/name). Please try again!';
            }
            target.LinkedIn__c = normLi;
            updatedLabels.add('LinkedIn URL');
        }
        String newLoc = AiJson.str(uf, 'currentLocation');
        if (newLoc != null) { target.Current_Location__c = newLoc; updatedLabels.add('Location'); }
        String newComp = AiJson.str(uf, 'currentCompany');
        if (newComp != null) { target.Current_Organization__c = newComp; updatedLabels.add('Company'); }
        String newDesig = AiJson.str(uf, 'designation');
        if (newDesig != null) { target.Designation__c = newDesig; updatedLabels.add('Designation'); }
        String newExp = AiJson.str(uf, 'experience');
        if (newExp != null) {
            target.Years_of_Experience__c = newExp;
            Decimal n = AiJson.toNumber(newExp);
            if (n != null) target.Experience_Years__c = n;
            updatedLabels.add('Experience');
        }

        if (updatedLabels.isEmpty()) {
            svc.Status__c = 'Completed';
            svc.Account__c = target.Id;
            svc.Status_Message__c = 'No fields changed.';
            update svc;
            return 'I found *' + target.Name + '*, just let me know which field you\'d like me to update (email, phone, LinkedIn, experience, location, or company).';
        }
        update target;

        List<Contact> cts = [SELECT Id FROM Contact WHERE AccountId = :target.Id AND Candidate_Contact__c = true LIMIT 1];
        if (!cts.isEmpty()) {
            Contact ct = cts[0];
            if (newEmail != null) { ct.Email = newEmail; ct.Personal_Email__c = newEmail; }
            if (newPhone != null) ct.Phone = newPhone;
            if (target.LinkedIn__c != null && newLi != null) ct.LinkedIn__c = target.LinkedIn__c;
            update ct;
        }

        svc.Detected_Type__c = IntakeController.TYPE_RESUME;
        svc.Account__c = target.Id;
        svc.Status__c = 'Completed';
        svc.Status_Message__c = 'Updated ' + String.join(updatedLabels, ', ') + ' on ' + target.Name + '.';
        update svc;

        String link = baseUrl + '/' + target.Id;
        return 'Done! I\'ve updated *' + String.join(updatedLabels, ', ') + '* for *' + target.Name + '*:\n' + link;
    }

    private static String handleVoiceUpdateJd(Service__c svc, VoiceAnalysis va, String baseUrl) {
        String nameHint = String.isNotBlank(va.targetName) ? va.targetName.trim() : null;
        Opportunity opp = findOpportunityByName(nameHint);
        if (opp == null) {
            svc.Status__c = 'Rejected';
            svc.Status_Message__c = 'Could not find a Job Description matching "' + nameHint + '".';
            update svc;
            return 'I couldn\'t find a Job Description matching *' + (nameHint == null ? 'that' : nameHint) + '*. Which role name should I update?';
        }
        Map<String, Object> uf = va.updateFields != null ? va.updateFields : new Map<String, Object>();
        List<String> updatedLabels = new List<String>();

        String newLoc = AiJson.str(uf, 'preferredLocation');
        if (newLoc != null) { opp.Job_Location__c = newLoc; updatedLabels.add('Location'); }
        String newSkills = AiJson.str(uf, 'skillsRequired');
        if (newSkills != null) { opp.Skills_Required__c = newSkills; updatedLabels.add('Skills'); }
        String newExp = AiJson.str(uf, 'experience');
        if (newExp != null) {
            opp.Experience_Required__c = newExp;
            updatedLabels.add('Experience');
        }
        String newAr = AiJson.str(uf, 'ar');
        if (newAr != null) {
            Decimal n = AiJson.toNumber(newAr);
            if (n != null) { opp.Resource_Needed__c = n; updatedLabels.add('Openings'); }
        }
        if (updatedLabels.isEmpty()) {
            svc.Status__c = 'Completed';
            svc.Opportunity__c = opp.Id;
            svc.Status_Message__c = 'No JD fields changed.';
            update svc;
            return 'I found *' + opp.Name + '*, tell me what you\'d like to update (location, skills, experience, or openings).';
        }
        update opp;
        svc.Detected_Type__c = IntakeController.TYPE_JD;
        svc.Opportunity__c = opp.Id;
        svc.Status__c = 'Completed';
        svc.Status_Message__c = 'Updated ' + String.join(updatedLabels, ', ') + ' on ' + opp.Name + '.';
        update svc;
        return 'Got it! Updated *' + String.join(updatedLabels, ', ') + '* on *' + opp.Name + '*:\n' + baseUrl + '/' + opp.Id;
    }

    private static Map<String, Object> handleVoiceDeleteLookup(
        Service__c svc, VoiceAnalysis va, WhatsApp_Chat_Session__c sess, String digits
    ) {
        Service__c target = WhatsAppWebhook.findDeleteTargetService(digits, va.targetType, va.targetName);
        if (target == null) {
            svc.Status__c = 'Completed';
            svc.Status_Message__c = 'No matching record found to delete.';
            update svc;
            return new Map<String, Object>{
                'text' => 'I couldn\'t find a recently created Candidate or Job Description matching "'
                    + (String.isBlank(va.targetName) ? 'that' : va.targetName) + '" to delete.'
            };
        }
        svc.Status__c = 'Completed';
        svc.Status_Message__c = 'Voice delete confirmation requested for ' + target.Id;
        update svc;

        String label = WhatsAppWebhook.formatDeleteRecordLabel(target);
        if (digits != null) {
            upsertSession(sess, digits, null, String.valueOf(target.Id), 'confirm_delete', Datetime.now().addMinutes(10));
        }
        return new Map<String, Object>{
            'text' => 'Just to be sure — do you want me to delete *' + label + '* from Salesforce and this intake?',
            'buttons' => WhatsAppWebhook.confirmDeleteButtonsJson()
        };
    }

    private static String handleVoiceOrgQuery(Service__c svc, VoiceAnalysis va, String baseUrl) {
        Map<String, Object> qs = va.querySpec != null ? va.querySpec : new Map<String, Object>();
        String objType = AiJson.str(qs, 'objectType');
        String stageFilter = AiJson.str(qs, 'stageFilter');
        String nameFilter = AiJson.str(qs, 'nameFilter');
        String locationFilter = AiJson.str(qs, 'locationFilter');
        String skillFilter = AiJson.str(qs, 'skillFilter');
        Integer lim = 15;
        if (qs.get('limit') != null) {
            Decimal d = AiJson.toNumber(qs.get('limit'));
            if (d != null && d.intValue() > 0 && d.intValue() <= 20) lim = d.intValue();
        }
        if (String.isBlank(objType)) objType = 'Summary';
        String reply;

        if (objType.equalsIgnoreCase('Opportunity')) {
            List<String> wheres = new List<String>();
            String stageLike;
            String namePat;
            String locPat;
            String skillPat;
            if (String.isNotBlank(stageFilter)) {
                String sf = stageFilter.trim().toLowerCase();
                if (sf == 'closed won' || sf == 'won') {
                    wheres.add('(IsClosed = true AND IsWon = true)');
                } else if (sf == 'closed lost' || sf == 'lost') {
                    wheres.add('(IsClosed = true AND IsWon = false)');
                } else if (sf == 'open') {
                    wheres.add('IsClosed = false');
                } else {
                    stageLike = '%' + stageFilter.trim() + '%';
                    wheres.add('StageName LIKE :stageLike');
                }
            }
            if (String.isNotBlank(nameFilter)) {
                namePat = '%' + nameFilter.trim() + '%';
                wheres.add('(Name LIKE :namePat OR Account.Name LIKE :namePat)');
            }
            if (String.isNotBlank(locationFilter)) {
                locPat = '%' + locationFilter.trim() + '%';
                wheres.add('Job_Location__c LIKE :locPat');
            }
            if (String.isNotBlank(skillFilter)) {
                skillPat = '%' + skillFilter.trim() + '%';
                wheres.add('Skills_Required__c LIKE :skillPat');
            }
            String soql = 'SELECT Id, Name, StageName, Account.Name, Amount, CloseDate, Job_Location__c, Experience_Required__c, Skills_Required__c FROM Opportunity'
                + (wheres.isEmpty() ? '' : ' WHERE ' + String.join(wheres, ' AND '))
                + ' ORDER BY LastModifiedDate DESC LIMIT :lim';
            List<Opportunity> opps = Database.query(soql);
            if (opps.isEmpty()) {
                reply = 'I didn\'t find any matching Opportunities in Salesforce.';
            } else {
                List<String> lines = new List<String>{
                    'Here are the *' + (String.isNotBlank(stageFilter) ? stageFilter + ' ' : '') + 'Opportunities* (' + opps.size() + '):',
                    ''
                };
                for (Integer i = 0; i < opps.size(); i++) {
                    Opportunity o = opps[i];
                    String meta = o.StageName + (o.Account != null ? (' · ' + o.Account.Name) : '');
                    if (opps.size() <= 5) {
                        if (String.isNotBlank(o.Job_Location__c)) meta += ' · ' + o.Job_Location__c;
                        if (o.Amount != null) meta += ' · Amount: ' + o.Amount.format();
                        if (String.isNotBlank(o.Skills_Required__c)) meta += ' · Skills: ' + o.Skills_Required__c.left(80);
                    }
                    lines.add((i + 1) + '. *' + o.Name + '* (' + meta + ')\n   ' + baseUrl + '/' + o.Id);
                }
                reply = String.join(lines, '\n').left(3900);
            }
        } else if (objType.equalsIgnoreCase('Account') || objType.equalsIgnoreCase('Candidate') || objType.equalsIgnoreCase('Client')) {
            List<String> wheres = new List<String>();
            String namePat;
            String locPat;
            Set<Id> skillAccIds;
            if (objType.equalsIgnoreCase('Candidate')) {
                wheres.add('(RecordType.DeveloperName = \'Candidates\' OR Type = \'Candidate\')');
            } else if (objType.equalsIgnoreCase('Client')) {
                wheres.add('RecordType.DeveloperName = \'Direct_Customers\'');
            }
            if (String.isNotBlank(nameFilter)) {
                namePat = '%' + nameFilter.trim() + '%';
                wheres.add('(Name LIKE :namePat OR Current_Organization__c LIKE :namePat OR Designation__c LIKE :namePat)');
            }
            if (String.isNotBlank(locationFilter)) {
                locPat = '%' + locationFilter.trim() + '%';
                wheres.add('Current_Location__c LIKE :locPat');
            }
            if (String.isNotBlank(skillFilter)) {
                String sp = '%' + skillFilter.trim() + '%';
                skillAccIds = new Set<Id>();
                for (Employee_Skill__c es : [SELECT Employee_Name__c FROM Employee_Skill__c WHERE Name LIKE :sp LIMIT 200]) {
                    if (es.Employee_Name__c != null) skillAccIds.add(es.Employee_Name__c);
                }
                wheres.add('Id IN :skillAccIds');
            }
            String soql = 'SELECT Id, Name, RecordType.Name, Personal_Email__c, Phone, LinkedIn__c, Current_Location__c, Current_Organization__c, Designation__c, Years_of_Experience__c FROM Account'
                + (wheres.isEmpty() ? '' : ' WHERE ' + String.join(wheres, ' AND '))
                + ' ORDER BY LastModifiedDate DESC LIMIT :lim';
            List<Account> accs = Database.query(soql);
            if (accs.isEmpty()) {
                reply = 'I didn\'t find any matching ' + objType + ' records in Salesforce.';
            } else {
                List<String> lines = new List<String>{
                    'Here are the *' + objType + ' records* (' + accs.size() + '):',
                    ''
                };
                for (Integer i = 0; i < accs.size(); i++) {
                    Account a = accs[i];
                    List<String> meta = new List<String>();
                    if (a.RecordType != null && String.isNotBlank(a.RecordType.Name)) meta.add(a.RecordType.Name);
                    if (accs.size() <= 5) {
                        if (String.isNotBlank(a.Designation__c)) meta.add(a.Designation__c);
                        if (String.isNotBlank(a.Years_of_Experience__c)) meta.add(a.Years_of_Experience__c);
                        if (String.isNotBlank(a.Current_Organization__c)) meta.add(a.Current_Organization__c);
                        if (String.isNotBlank(a.Current_Location__c)) meta.add(a.Current_Location__c);
                        if (String.isNotBlank(a.Personal_Email__c)) meta.add(a.Personal_Email__c);
                        if (String.isNotBlank(a.Phone)) meta.add(a.Phone);
                    }
                    String suffix = meta.isEmpty() ? '' : (' (' + String.join(meta, ' · ') + ')');
                    lines.add((i + 1) + '. *' + a.Name + '*' + suffix + '\n   ' + baseUrl + '/' + a.Id);
                }
                reply = String.join(lines, '\n').left(3900);
            }
        } else {
            Integer candCount = [SELECT COUNT() FROM Account WHERE RecordType.DeveloperName = 'Candidates' OR Type = 'Candidate'];
            Integer clientCount = [SELECT COUNT() FROM Account WHERE RecordType.DeveloperName = 'Direct_Customers'];
            Integer openOpps = [SELECT COUNT() FROM Opportunity WHERE IsClosed = false];
            Integer wonOpps = [SELECT COUNT() FROM Opportunity WHERE IsClosed = true AND IsWon = true];
            reply = 'Here is your Salesforce Org snapshot:\n\n'
                + '• *Candidates:* ' + candCount + '\n'
                + '• *Client Accounts:* ' + clientCount + '\n'
                + '• *Open Opportunities:* ' + openOpps + '\n'
                + '• *Closed Won Opportunities:* ' + wonOpps + '\n\n'
                + 'Ask me for any specific list or record anytime (e.g. "Share Closed Won opportunities" or "Find candidate Arun Kumar").';
        }

        svc.Status__c = 'Completed';
        svc.Detected_Type__c = 'Other';
        svc.Status_Message__c = 'Voice org query completed.';
        update svc;
        return reply;
    }

    private static Account findCandidateByName(String nameHint) {
        if (String.isBlank(nameHint)) return null;
        String likePat = '%' + nameHint.trim() + '%';
        List<Account> accs = [
            SELECT Id, Name, Personal_Email__c, Phone, LinkedIn__c, Current_Location__c,
                   Current_Organization__c, Designation__c, Years_of_Experience__c, Experience_Years__c
            FROM Account
            WHERE (RecordType.DeveloperName = 'Candidates' OR Type = 'Candidate')
              AND Name LIKE :likePat
            ORDER BY LastModifiedDate DESC
            LIMIT 1
        ];
        return accs.isEmpty() ? null : accs[0];
    }

    private static Opportunity findOpportunityByName(String nameHint) {
        if (String.isBlank(nameHint)) return null;
        String likePat = '%' + nameHint.trim() + '%';
        List<Opportunity> opps = [
            SELECT Id, Name, Job_Location__c, Skills_Required__c, Experience_Required__c, Resource_Needed__c
            FROM Opportunity
            WHERE Name LIKE :likePat
            ORDER BY LastModifiedDate DESC
            LIMIT 1
        ];
        return opps.isEmpty() ? null : opps[0];
    }

    private static String buildResumeJson(Map<String, Object> candData) {
        Map<String, Object> d = candData != null ? candData : new Map<String, Object>();
        Object skills = d.containsKey('skills') ? d.get('skills') : new List<Object>();
        Map<String, Object> acc = new Map<String, Object>{
            'name' => d.get('name'),
            'email' => d.get('email'),
            'phone' => d.get('phone'),
            'linkedin' => d.get('linkedin'),
            'experience' => d.get('experience'),
            'currentLocation' => d.get('currentLocation'),
            'currentCompany' => d.get('currentCompany'),
            'designation' => d.get('designation'),
            'degree' => d.get('degree'),
            'summary' => d.get('summary')
        };
        return JSON.serialize(new Map<String, Object>{
            'documentType' => 'Resume',
            'resumes' => new List<Object>{
                new Map<String, Object>{
                    'account' => acc,
                    'skills' => skills,
                    'certifications' => new List<Object>(),
                    'projects' => new List<Object>()
                }
            }
        });
    }

    private static String buildJdJson(Map<String, Object> jobData) {
        Map<String, Object> d = jobData != null ? jobData : new Map<String, Object>();
        return JSON.serialize(new Map<String, Object>{
            'documentType' => 'Job Description',
            'jobs' => new List<Object>{
                new Map<String, Object>{ 'jobDescription' => d }
            }
        });
    }

    private static void upsertSession(
        WhatsApp_Chat_Session__c existing, String digits, String selType,
        String pendingId, String pendingStep, Datetime expiresAt
    ) {
        WhatsApp_Chat_Session__c cs = existing != null ? existing : new WhatsApp_Chat_Session__c(Phone_Digits__c = digits);
        cs.Selected_Type__c = selType;
        cs.Pending_Service_Id__c = pendingId;
        cs.Pending_Step__c = pendingStep;
        cs.Expires_At__c = expiresAt;
        Database.upsert(cs, WhatsApp_Chat_Session__c.Fields.Phone_Digits__c, false);
    }

    private static void clearSession(WhatsApp_Chat_Session__c existing, String digits) {
        if (existing == null) return;
        upsertSession(existing, digits, null, null, null, null);
    }

    /** Sends the humanoid WhatsApp reply in a clean async transaction (no uncommitted DML). */
    public class SendReplyQueueable implements Queueable, Database.AllowsCallouts {
        private String toPhone;
        private String bodyText;
        private String buttonsJson;

        public SendReplyQueueable(String toPhone, String bodyText, String buttonsJson) {
            this.toPhone = toPhone;
            this.bodyText = bodyText;
            this.buttonsJson = buttonsJson;
        }

        public void execute(QueueableContext ctx) {
            if (String.isNotBlank(buttonsJson)) {
                WhatsAppUtils.sendInteractiveButtonsSync(null, bodyText, null, buttonsJson, toPhone);
            } else {
                WhatsAppUtils.sendTextMessageSync(bodyText, toPhone);
            }
        }
    }
}