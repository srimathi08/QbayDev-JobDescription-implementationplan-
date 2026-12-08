/**
 * Shared caller for Einstein prompt templates (P12 Shared Apex Services, 07-12-2026).
 *
 * One place that builds the Prompt Builder request, calls Einstein (or the test answer), and returns the text.
 * It reproduces exactly what the classes did before, each in its own copy:
 *   - inputs are passed as given ('Input:File' -> a file value, 'Input:job' -> text ...);
 *   - applicationName is set only when the caller asks for it (JD_Prompt and GeneratedSearch used 'PromptBuilderPreview');
 *   - isPreview = false;
 *   - an empty answer throws CalloutException with the caller's own message (that text reaches status messages);
 *   - in tests the caller's mock text is returned through the same empty-answer check.
 * It does not log: callers keep logging their failures as before (UtilityClass.createElog).
 *
 * Callers move to this class one area at a time, each behind its Intake Setting switch (see IntakeRouter).
 * Later (P10 / P13) the outage pause and fallbacks are added here, once, for every caller.
 */
public without sharing class AiService {

    /** One prompt-template call. */
    public class Request {
        public String template;
        public Map<String, Object> inputs = new Map<String, Object>();
        public String applicationName;
        public String emptyMessage = 'The AI returned an empty answer.';
        public String mock;      // answer used when Test.isRunningTest()
        public String source;    // calling class (for future logging / usage counts)

        public Request(String template) {
            this.template = template;
        }

        /** Adds one template input, for example input('Input:File', AiService.fileInput(docId)). */
        public Request input(String name, Object value) {
            inputs.put(name, value);
            return this;
        }
    }

    /** Input value for a file input (ContentDocument), as the callers built it before. */
    public static Map<String, String> fileInput(Id contentDocumentId) {
        return new Map<String, String>{ 'id' => contentDocumentId, 'type' => 'ContentDocument' };
    }

    /** Input value for a record input (for example a Service__c), as JD_Prompt was called before. */
    public static Map<String, String> recordInput(Id recordId) {
        return new Map<String, String>{ 'id' => recordId };
    }

    /** Calls the template and returns the first answer's text. Throws CalloutException(emptyMessage) on an empty answer. */
    public static String call(Request r) {
        if (r == null || String.isBlank(r.template)) throw new IllegalArgumentException('No prompt template was given.');
        ConnectApi.EinsteinPromptTemplateGenerationsInput input = new ConnectApi.EinsteinPromptTemplateGenerationsInput();
        input.inputParams = new Map<String, ConnectApi.WrappedValue>();
        for (String name : r.inputs.keySet()) {
            ConnectApi.WrappedValue w = new ConnectApi.WrappedValue();
            w.value = r.inputs.get(name);
            input.inputParams.put(name, w);
        }
        input.additionalConfig = new ConnectApi.EinsteinLlmAdditionalConfigInput();
        if (String.isNotBlank(r.applicationName)) input.additionalConfig.applicationName = r.applicationName;
        input.isPreview = false;

        ConnectApi.EinsteinPromptTemplateGenerationsRepresentation output = Test.isRunningTest()
            ? fakeOutput(r.mock)
            : ConnectApi.EinsteinLLM.generateMessagesForPromptTemplate(r.template, input);
        return textOf(output, r.emptyMessage);
    }

    /** First answer's text, or CalloutException(emptyMessage) when Einstein returned nothing (same as CandidateCreationPrompt.textOf). */
    public static String textOf(ConnectApi.EinsteinPromptTemplateGenerationsRepresentation response, String emptyMessage) {
        if (response == null || response.generations == null || response.generations.isEmpty()
                || String.isBlank(response.generations[0].text)) {
            throw new CalloutException(emptyMessage);
        }
        return response.generations[0].text;
    }

    /** Test stand-in for the Einstein answer (same as CandidateCreationPrompt.fakeOutput). */
    public static ConnectApi.EinsteinPromptTemplateGenerationsRepresentation fakeOutput(String text) {
        ConnectApi.EinsteinPromptTemplateGenerationsRepresentation r = new ConnectApi.EinsteinPromptTemplateGenerationsRepresentation();
        r.generations = new List<ConnectApi.EinsteinLLMGenerationItemOutput>();
        ConnectApi.EinsteinLLMGenerationItemOutput g = new ConnectApi.EinsteinLLMGenerationItemOutput();
        g.text = text;
        r.generations.add(g);
        return r;
    }

    /** The JSON part of an AI answer: drops ``` fences and text around the outer braces (same as JobMatchJob.cleanJson). */
    public static String cleanJson(String s) {
        String t = s == null ? '' : s.replace('```json', '').replace('```', '').trim();
        Integer a = t.indexOf('{');
        Integer b = t.lastIndexOf('}');
        return (a >= 0 && b > a) ? t.substring(a, b + 1) : t;
    }

    /** cleanJson + JSON.deserializeUntyped (same as LinkedInScoreJob.parseJson); throws on invalid JSON. */
    public static Map<String, Object> parseJson(String s) {
        return (Map<String, Object>) JSON.deserializeUntyped(cleanJson(s));
    }

    // =====================================================================
    // P10 Fallback for intake (08-12-2026): what kind of AI failure this is, and the outage pause.
    // Used only by callers that switch the fallback on (email: Intake Setting "AI Fallback Email").
    // =====================================================================

    /** Temporary: outage, timeout, usage limit, empty or unreadable answer. Worth waiting and trying again. */
    public static final String KIND_TEMPORARY = 'TEMPORARY';
    /** The AI provider cannot process this file (for example a damaged or locked file). Trying again does not help. */
    public static final String KIND_FILE = 'FILE';
    /** Einstein is not set up for the running user (permission, feature off, template missing). Needs an admin. */
    public static final String KIND_SETUP = 'SETUP';

    /** This many temporary AI failures within the pause window pause the AI calls of the callers that check isPaused(). */
    public static final Integer PAUSE_AFTER_FAILURES = 5;

    /** Tests: number of recent temporary failures to assume (null = count the Error_Log__c rows). */
    @TestVisible private static Integer recentFailuresInTests;
    /** Tests: whether a setup alert was already sent in the last hour (null = check the Error_Log__c rows). */
    @TestVisible private static Boolean setupAlertSentInTests;

    /** The kind of an AI failure, from the exception. */
    public static String errorKind(Exception e) {
        return errorKindFromText(e == null ? null : e.getMessage());
    }

    /** The kind of an AI failure, from its message (also used on saved status messages). */
    public static String errorKindFromText(String message) {
        String t = message == null ? '' : message.toLowerCase();
        if (t.contains('file could not be processed') || t.contains('try again with a different file')) return KIND_FILE;
        if (t.contains('insufficient privileges') || t.contains('not currently enabled') || t.contains('not enabled for')
                || (t.contains('template') && (t.contains('not found') || t.contains('inactive') || t.contains('not active')
                    || t.contains('does not exist') || t.contains('doesn\'t exist')))) {
            return KIND_SETUP;
        }
        return KIND_TEMPORARY;
    }

    /** Logs an AI failure as AiService / temporary, file or setup (the outage pause counts the temporary ones). */
    public static void recordFailure(Exception e, String kind) {
        String method = kind == KIND_SETUP ? 'setup' : (kind == KIND_FILE ? 'file' : 'temporary');
        UtilityClass.createElog(e, 'AiService', method);
    }

    /** True when at least PAUSE_AFTER_FAILURES temporary AI failures were logged in the last pauseMinutes minutes. */
    public static Boolean isPaused(Integer pauseMinutes) {
        if (pauseMinutes == null || pauseMinutes <= 0) return false;
        Integer recent = recentFailuresInTests;
        if (recent == null) {
            Datetime since = Datetime.now().addMinutes(-pauseMinutes);
            recent = [SELECT COUNT() FROM Error_Log__c WHERE Class_Name__c = 'AiService' AND Method_Name__c = 'temporary'
                      AND CreatedDate >= :since];
        }
        return recent >= PAUSE_AFTER_FAILURES;
    }

    /** True when no setup problem was logged in the last hour (so one alert per hour at most). */
    public static Boolean setupAlertDue() {
        if (setupAlertSentInTests != null) return !setupAlertSentInTests;
        Datetime since = Datetime.now().addHours(-1);
        return [SELECT COUNT() FROM Error_Log__c WHERE Class_Name__c = 'AiService' AND Method_Name__c = 'setup'
                AND CreatedDate >= :since] == 0;
    }

    /** True for a saved status message that says the AI step failed (router or processor). */
    public static Boolean isAiFailureMessage(String message) {
        if (String.isBlank(message)) return false;
        String t = message.toLowerCase();
        return t.startsWith('the ai service could not') || t.contains('returned an empty response')
            || t.contains('returned an empty answer') || t.contains('response could not be read')
            || t.contains('unhandled provider error');
    }
}