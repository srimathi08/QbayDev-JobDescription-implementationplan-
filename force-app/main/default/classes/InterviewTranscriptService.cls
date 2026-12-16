/**
 * Handles Interview Transcript & MP4 screen-recording audio transcription,
 * technical-question extraction via Einstein Prompt Builder (AiService),
 * and automatic persistence into Interview_Question__c (Interview_Questions__c Rich Text Area).
 */
public with sharing class InterviewTranscriptService {

    public static final String DEFAULT_WHISPER_ENDPOINT = 'https://api.groq.com/openai/v1/audio/transcriptions';
    public static final String DEFAULT_WHISPER_MODEL = 'whisper-large-v3-turbo';
    public static final String PROMPT_TEMPLATE = 'Interview_Transcript_Extractor';

    public class TranscriptResult {
        @AuraEnabled public Id recordId;
        @AuraEnabled public Id candidateId;
        @AuraEnabled public String candidateName;
        @AuraEnabled public Id opportunityId;
        @AuraEnabled public String opportunityName;
        @AuraEnabled public Date interviewDate;
        @AuraEnabled public Integer questionCount = 0;
        @AuraEnabled public String questionsHtml;
        @AuraEnabled public List<String> questions = new List<String>();
        @AuraEnabled public String rawTranscript;
    }

    /** Returns whether a Whisper API key is configured in Transcript_Setting__c (never exposes the key). */
    @AuraEnabled(cacheable=true)
    public static Map<String, Object> getTranscriptConfigStatus() {
        Transcript_Setting__c cfg = Transcript_Setting__c.getOrgDefaults();
        return new Map<String, Object>{
            'hasApiKey' => (cfg != null && String.isNotBlank(cfg.Api_Key__c)),
            'endpointUrl' => (cfg != null && String.isNotBlank(cfg.Endpoint_Url__c)) ? cfg.Endpoint_Url__c.trim() : DEFAULT_WHISPER_ENDPOINT,
            'modelName' => (cfg != null && String.isNotBlank(cfg.Model_Name__c)) ? cfg.Model_Name__c.trim() : DEFAULT_WHISPER_MODEL
        };
    }

    /** Saves the free/open-source Whisper API key and optional endpoint/model into Protected Custom Setting. */
    @AuraEnabled
    public static void saveTranscriptConfig(String apiKey, String endpointUrl, String modelName) {
        Transcript_Setting__c cfg = Transcript_Setting__c.getOrgDefaults();
        if (cfg == null) cfg = new Transcript_Setting__c();
        if (String.isNotBlank(apiKey)) cfg.Api_Key__c = apiKey.trim().left(255);
        cfg.Endpoint_Url__c = String.isNotBlank(endpointUrl) ? endpointUrl.trim().left(255) : DEFAULT_WHISPER_ENDPOINT;
        cfg.Model_Name__c = String.isNotBlank(modelName) ? modelName.trim().left(100) : DEFAULT_WHISPER_MODEL;
        upsert cfg;
    }

    /**
     * Sends a single WAV audio chunk (base64, <= 45s) extracted from an MP4 recording
     * to the configured free/open-source Whisper endpoint and returns the spoken text.
     */
    @AuraEnabled
    public static String transcribeAudioChunk(String base64Wav, String fileName) {
        if (String.isBlank(base64Wav)) {
            throw error('Audio chunk payload is empty.');
        }
        Transcript_Setting__c cfg = Transcript_Setting__c.getOrgDefaults();
        if (cfg == null || String.isBlank(cfg.Api_Key__c)) {
            throw error('Free Whisper API key is not configured. Click "API Setup" to add your free Groq API key (console.groq.com), or upload a .vtt / .txt transcript file.');
        }

        String endpoint = String.isNotBlank(cfg.Endpoint_Url__c) ? cfg.Endpoint_Url__c.trim() : DEFAULT_WHISPER_ENDPOINT;
        String model = String.isNotBlank(cfg.Model_Name__c) ? cfg.Model_Name__c.trim() : DEFAULT_WHISPER_MODEL;
        String safeFile = String.isBlank(fileName) ? 'chunk.wav' : fileName.replaceAll('[^A-Za-z0-9._-]', '_');
        if (!safeFile.toLowerCase().endsWith('.wav')) safeFile += '.wav';

        String boundary = '----QbayWhisperBoundary' + String.valueOf(Crypto.getRandomInteger()).replace('-', '');
        Blob audioBlob = EncodingUtil.base64Decode(base64Wav);
        Blob bodyBlob = buildMultipartAudioBody(boundary, audioBlob, safeFile, model);

        HttpRequest req = new HttpRequest();
        req.setEndpoint(endpoint);
        req.setMethod('POST');
        req.setTimeout(120000);
        req.setHeader('Authorization', 'Bearer ' + cfg.Api_Key__c.trim());
        req.setHeader('Content-Type', 'multipart/form-data; boundary=' + boundary);
        req.setBodyAsBlob(bodyBlob);

        HttpResponse res = new Http().send(req);
        if (res.getStatusCode() < 200 || res.getStatusCode() >= 300) {
            throw error('Transcription API error (' + res.getStatusCode() + '): ' + res.getBody());
        }
        Map<String, Object> parsed = (Map<String, Object>) JSON.deserializeUntyped(res.getBody());
        return parsed != null && parsed.get('text') != null ? String.valueOf(parsed.get('text')).trim() : '';
    }

    /** Builds binary-safe multipart/form-data body for Whisper /audio/transcriptions. */
    @TestVisible
    private static Blob buildMultipartAudioBody(String boundary, Blob fileBlob, String fileName, String modelName) {
        String headerPart =
            '--' + boundary + '\r\n'
            + 'Content-Disposition: form-data; name="model"\r\n\r\n'
            + modelName + '\r\n'
            + '--' + boundary + '\r\n'
            + 'Content-Disposition: form-data; name="response_format"\r\n\r\n'
            + 'json\r\n'
            + '--' + boundary + '\r\n'
            + 'Content-Disposition: form-data; name="prompt"\r\n\r\n'
            + 'Technical job interview transcript with questions on Salesforce, Apex, LWC, @api, Flows, SOQL, triggers, and software engineering.\r\n'
            + '--' + boundary + '\r\n'
            + 'Content-Disposition: form-data; name="file"; filename="' + fileName + '"\r\n'
            + 'Content-Type: audio/wav\r\n\r\n';
        String footerPart = '\r\n--' + boundary + '--\r\n';

        String headerHex = EncodingUtil.convertToHex(Blob.valueOf(headerPart));
        String fileHex = EncodingUtil.convertToHex(fileBlob);
        String footerHex = EncodingUtil.convertToHex(Blob.valueOf(footerPart));
        return EncodingUtil.convertFromHex(headerHex + fileHex + footerHex);
    }

    /**
     * Normalizes a transcript (.vtt / .srt / .txt / Whisper output), extracts ONLY technical questions
     * plus Candidate Name, Opportunity Name, and Interview Date using Einstein Prompt Builder,
     * and auto-saves an Interview_Question__c record.
     */
    @AuraEnabled
    public static TranscriptResult processTranscriptAndAutoSave(
        String rawTranscript,
        String fileName,
        Id candidateIdOverride,
        Id opportunityIdOverride,
        Date interviewDateOverride
    ) {
        if (String.isBlank(rawTranscript)) {
            throw error('Transcript text is empty. Please upload an MP4 recording or transcript file.');
        }

        String cleaned = normalizeTranscriptText(rawTranscript);
        String promptInput = (String.isNotBlank(fileName) ? '[Filename: ' + fileName.trim() + ']\n' : '')
            + cleaned.left(45000);

        String rawAi;
        try {
            AiService.Request aiReq = new AiService.Request(PROMPT_TEMPLATE)
                .input('Input:TranscriptText', promptInput);
            aiReq.source = 'InterviewTranscriptService';
            aiReq.emptyMessage = 'AI could not extract technical questions from the transcript.';
            aiReq.mock = '{"candidateName":"Test Candidate","opportunityName":"Salesforce Developer","interviewDate":"2026-12-10","questions":["What is Salesforce","What is Apex."]}';
            rawAi = AiService.call(aiReq);
        } catch (Exception aiEx) {
            rawAi = extractWithGroqFallback(promptInput, aiEx);
        }
        String jsonStr = AiService.cleanJson(rawAi);
        Map<String, Object> parsed;
        try {
            parsed = (Map<String, Object>) JSON.deserializeUntyped(jsonStr);
        } catch (Exception e) {
            throw error('Could not parse extracted interview questions: ' + e.getMessage());
        }

        String extractedCandidate = parsed != null && parsed.get('candidateName') != null
            ? String.valueOf(parsed.get('candidateName')).trim() : null;
        String extractedOpp = parsed != null && parsed.get('opportunityName') != null
            ? String.valueOf(parsed.get('opportunityName')).trim() : null;
        Date extractedDate = parseDateSafe(parsed != null ? parsed.get('interviewDate') : null);

        List<String> formattedQuestions = normalizeQuestions(parsed != null ? (List<Object>) parsed.get('questions') : null);
        if (formattedQuestions.isEmpty()) {
            throw error('No technical interview questions were found in this transcript.');
        }

        Account matchedCandidate = resolveCandidate(candidateIdOverride, extractedCandidate);
        Opportunity matchedOpp = resolveOpportunity(opportunityIdOverride, extractedOpp);
        Date finalDate = interviewDateOverride != null ? interviewDateOverride : (extractedDate != null ? extractedDate : Date.today());

        String html = buildRichTextQuestionsHtml(formattedQuestions);
        String plain = buildNumberedPlainText(formattedQuestions);

        Interview_Question__c rec = new Interview_Question__c(
            Candidate_Name__c = matchedCandidate != null ? matchedCandidate.Id : null,
            Opportunity_Name__c = matchedOpp != null ? matchedOpp.Id : null,
            Interview_Date__c = finalDate,
            Interview_Questions__c = html.left(32768),
            Question__c = plain.left(50000)
        );
        insert rec;

        TranscriptResult out = new TranscriptResult();
        out.recordId = rec.Id;
        out.candidateId = matchedCandidate != null ? matchedCandidate.Id : null;
        out.candidateName = matchedCandidate != null ? matchedCandidate.Name : extractedCandidate;
        out.opportunityId = matchedOpp != null ? matchedOpp.Id : null;
        out.opportunityName = matchedOpp != null ? matchedOpp.Name : extractedOpp;
        out.interviewDate = finalDate;
        out.questions = formattedQuestions;
        out.questionCount = formattedQuestions.size();
        out.questionsHtml = html;
        out.rawTranscript = cleaned;
        return out;
    }

    /** Strips VTT/SRT timestamps and cue numbers while preserving speaker labels and spoken sentences. */
    @TestVisible
    private static String normalizeTranscriptText(String raw) {
        if (String.isBlank(raw)) return '';
        List<String> outLines = new List<String>();
        for (String line : raw.replace('\r\n', '\n').replace('\r', '\n').split('\n')) {
            String t = line.trim();
            if (String.isBlank(t)) continue;
            if (t == 'WEBVTT' || t.startsWith('NOTE ')) continue;
            if (Pattern.matches('^\\d+$', t)) continue;
            if (t.contains('-->') && Pattern.matches('.*\\d{2}:\\d{2}.*-->.*', t)) continue;
            // Remove inline VTT <v Speaker> tags while keeping speaker text readable
            t = t.replaceAll('<v\\s+([^>]+)>', '$1: ').replaceAll('</?v>', '').replaceAll('<[^>]+>', '').trim();
            if (String.isNotBlank(t)) outLines.add(t);
        }
        return String.join(outLines, '\n');
    }

    /** Ensures every technical question is clean, unprefixed, and ends with '?'. */
    @TestVisible
    private static List<String> normalizeQuestions(List<Object> rawList) {
        List<String> out = new List<String>();
        if (rawList == null) return out;
        Set<String> seen = new Set<String>();
        for (Object item : rawList) {
            if (item == null) continue;
            String q = String.valueOf(item).normalizeSpace();
            // Strip leading numbering or bullets like "1.", "1)", "-", "*"
            q = q.replaceFirst('^(?:\\d+[.)]|[-*•])\\s*', '').trim();
            if (String.isBlank(q)) continue;
            while (q.endsWith('.') || q.endsWith('!') || q.endsWith(',') || q.endsWith(';')) {
                q = q.substring(0, q.length() - 1).trim();
            }
            if (!q.endsWith('?')) q += '?';
            String key = q.toLowerCase();
            if (!seen.contains(key)) {
                seen.add(key);
                out.add(q);
            }
        }
        return out;
    }

    public static String buildRichTextQuestionsHtml(List<String> questions) {
        List<String> items = new List<String>();
        for (String q : questions) {
            items.add('<li>' + q.escapeHtml4() + '</li>');
        }
        return '<ol>' + String.join(items, '') + '</ol>';
    }

    public static String buildNumberedPlainText(List<String> questions) {
        List<String> lines = new List<String>();
        for (Integer i = 0; i < questions.size(); i++) {
            lines.add((i + 1) + '. ' + questions[i]);
        }
        return String.join(lines, '\n');
    }

    private static Date parseDateSafe(Object raw) {
        if (raw == null) return null;
        String s = String.valueOf(raw).trim();
        if (String.isBlank(s) || s.equalsIgnoreCase('null')) return null;
        try {
            return Date.valueOf(s.left(10));
        } catch (Exception ignored) {
            return null;
        }
    }

    private static Account resolveCandidate(Id overrideId, String candidateName) {
        if (overrideId != null) {
            List<Account> byId = [SELECT Id, Name FROM Account WHERE Id = :overrideId LIMIT 1];
            if (!byId.isEmpty()) return byId[0];
        }
        if (String.isBlank(candidateName)) return null;
        String clean = candidateName.trim();
        List<Account> exact = [
            SELECT Id, Name FROM Account
            WHERE Name = :clean AND (RecordType.DeveloperName = 'Candidates' OR Type = 'Candidate')
            LIMIT 1
        ];
        if (!exact.isEmpty()) return exact[0];
        String likePat = '%' + clean + '%';
        List<Account> fuzzy = [
            SELECT Id, Name FROM Account
            WHERE Name LIKE :likePat AND (RecordType.DeveloperName = 'Candidates' OR Type = 'Candidate')
            ORDER BY LastModifiedDate DESC
            LIMIT 1
        ];
        return fuzzy.isEmpty() ? null : fuzzy[0];
    }

    private static Opportunity resolveOpportunity(Id overrideId, String oppName) {
        if (overrideId != null) {
            List<Opportunity> byId = [SELECT Id, Name FROM Opportunity WHERE Id = :overrideId LIMIT 1];
            if (!byId.isEmpty()) return byId[0];
        }
        if (String.isBlank(oppName)) return null;
        String clean = oppName.trim();
        List<Opportunity> exact = [SELECT Id, Name FROM Opportunity WHERE Name = :clean ORDER BY LastModifiedDate DESC LIMIT 1];
        if (!exact.isEmpty()) return exact[0];
        String likePat = '%' + clean + '%';
        List<Opportunity> fuzzy = [SELECT Id, Name FROM Opportunity WHERE Name LIKE :likePat ORDER BY LastModifiedDate DESC LIMIT 1];
        return fuzzy.isEmpty() ? null : fuzzy[0];
    }

    @TestVisible
    private static String extractWithGroqFallback(String transcriptInput, Exception originalErr) {
        Transcript_Setting__c cfg = Transcript_Setting__c.getOrgDefaults();
        if (cfg == null || String.isBlank(cfg.Api_Key__c)) {
            throw error('Prompt template is not activated yet (' + originalErr.getMessage() + '). Please activate "Interview Transcript Extractor" in Setup -> Prompt Builder.');
        }

        String systemPrompt =
            'Read the ENTIRE interview transcript from start to finish and extract EVERY technical or role-specific interview question '
            + 'asked by the interviewer, along with candidateName, opportunityName, and interviewDate (YYYY-MM-DD or null). '
            + 'Speaker labels may be missing and audio transcription may omit question marks, so also capture technical prompts like '
            + '"Tell me about...", "Explain...", "Walk me through...", "Difference between...", "How do you...", and follow-up technical questions, '
            + 'rephrasing each into a clean question ending with "?". '
            + 'Do NOT include greetings, small talk, logistics, or the candidate\'s answers. '
            + 'Preserve exact chronological order and do not omit any technical question. '
            + 'Return ONLY valid JSON: {"candidateName":"","opportunityName":"","interviewDate":null,"questions":["What is Salesforce?"]}';

        HttpRequest req = new HttpRequest();
        req.setEndpoint('https://api.groq.com/openai/v1/chat/completions');
        req.setMethod('POST');
        req.setTimeout(120000);
        req.setHeader('Authorization', 'Bearer ' + cfg.Api_Key__c.trim());
        req.setHeader('Content-Type', 'application/json');
        req.setBody(JSON.serialize(new Map<String, Object>{
            'model' => 'openai/gpt-oss-120b',
            'temperature' => 0,
            'response_format' => new Map<String, String>{ 'type' => 'json_object' },
            'messages' => new List<Map<String, String>>{
                new Map<String, String>{ 'role' => 'system', 'content' => systemPrompt },
                new Map<String, String>{ 'role' => 'user', 'content' => transcriptInput }
            }
        }));

        HttpResponse res = new Http().send(req);
        if (res.getStatusCode() < 200 || res.getStatusCode() >= 300) {
            throw error('AI extraction failed (' + originalErr.getMessage() + '; fallback HTTP ' + res.getStatusCode() + ').');
        }
        Map<String, Object> body = (Map<String, Object>) JSON.deserializeUntyped(res.getBody());
        List<Object> choices = body != null ? (List<Object>) body.get('choices') : null;
        if (choices == null || choices.isEmpty()) {
            throw error('AI returned no choices.');
        }
        Map<String, Object> msg = (Map<String, Object>) ((Map<String, Object>) choices[0]).get('message');
        return msg != null && msg.get('content') != null ? String.valueOf(msg.get('content')) : '';
    }

    private static AuraHandledException error(String message) {
        AuraHandledException e = new AuraHandledException(message);
        e.setMessage(message);
        return e;
    }
}