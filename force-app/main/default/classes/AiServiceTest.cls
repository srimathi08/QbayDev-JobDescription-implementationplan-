@isTest
private class AiServiceTest {

    @isTest
    static void returnsTheAnswerText() {
        AiService.Request r = new AiService.Request('Intake_Document_Classifier')
            .input('Input:File', AiService.fileInput('069000000000001AAA'));
        r.mock = '{"documentType":"Resume"}';
        System.assertEquals('{"documentType":"Resume"}', AiService.call(r));
        System.assertEquals(1, r.inputs.size());
    }

    @isTest
    static void emptyAnswerThrowsTheCallersMessage() {
        AiService.Request r = new AiService.Request('JD_Prompt').input('Input:Document', AiService.recordInput('a0E000000000001AAA'));
        r.applicationName = 'PromptBuilderPreview';
        r.emptyMessage = 'The JD prompt returned an empty response.';
        try {
            AiService.call(r);
            System.assert(false, 'expected an exception');
        } catch (CalloutException e) {
            System.assertEquals('The JD prompt returned an empty response.', e.getMessage());
        }
    }

    @isTest
    static void sameAsTheExistingHelpers() {
        // AiService.textOf / fakeOutput must behave exactly like CandidateCreationPrompt's, which other classes use
        System.assertEquals(CandidateCreationPrompt.textOf(CandidateCreationPrompt.fakeOutput('abc'), 'x'),
            AiService.textOf(AiService.fakeOutput('abc'), 'x'));
        for (String blank : new List<String>{ null, '', '  ' }) {
            String oldMsg, newMsg;
            try { CandidateCreationPrompt.textOf(CandidateCreationPrompt.fakeOutput(blank), 'empty'); } catch (CalloutException e) { oldMsg = e.getMessage(); }
            try { AiService.textOf(AiService.fakeOutput(blank), 'empty'); } catch (CalloutException e) { newMsg = e.getMessage(); }
            System.assertEquals(oldMsg, newMsg);
            System.assertEquals('empty', newMsg);
        }
        try {
            AiService.textOf(null, 'nothing');
            System.assert(false);
        } catch (CalloutException e) {
            System.assertEquals('nothing', e.getMessage());
        }
        System.assertEquals('ContentDocument', AiService.fileInput('069000000000001AAA').get('type'));
        System.assertEquals(1, AiService.recordInput('a0E000000000001AAA').size());
    }

    @isTest
    static void missingTemplateIsRefused() {
        try {
            AiService.call(new AiService.Request(''));
            System.assert(false);
        } catch (IllegalArgumentException e) {
            System.assert(e.getMessage().contains('template'));
        }
        try {
            AiService.call(null);
            System.assert(false);
        } catch (IllegalArgumentException e) {
            System.assert(e.getMessage().contains('template'));
        }
    }

    // ---------------- P10: kinds of AI failure and the outage pause ----------------

    @isTest
    static void aiFailuresAreSortedByKind() {
        // messages seen in qbaydev (Error_Log__c, 25 Nov - 2 Dec 2026)
        System.assertEquals(AiService.KIND_FILE, AiService.errorKindFromText(
            'Unhandled provider error: The uploaded file could not be processed. Please try again with a different file.'));
        System.assertEquals(AiService.KIND_SETUP, AiService.errorKindFromText(
            'Insufficient Privileges: This feature is not currently enabled for this user.'));
        System.assertEquals(AiService.KIND_SETUP, AiService.errorKindFromText('Prompt template JD_Prompt not found'));
        for (String temporary : new List<String>{ 'Read timed out', '503 Service Unavailable', 'Rate limit exceeded',
                'The file classifier returned an empty response.', 'The file classifier response could not be read.', null }) {
            System.assertEquals(AiService.KIND_TEMPORARY, AiService.errorKindFromText(temporary), temporary == null ? 'no message' : temporary);
        }
        System.assertEquals(AiService.KIND_TEMPORARY, AiService.errorKind(new CalloutException('timeout')));
    }

    @isTest
    static void outagePauseCountsRecentTemporaryFailures() {
        System.assertEquals(false, AiService.isPaused(0), '0 = never pause');
        System.assertEquals(false, AiService.isPaused(null));
        System.assertEquals(false, AiService.isPaused(10), 'no failures logged');
        AiService.recentFailuresInTests = AiService.PAUSE_AFTER_FAILURES;
        System.assertEquals(true, AiService.isPaused(10));
        AiService.recentFailuresInTests = AiService.PAUSE_AFTER_FAILURES - 1;
        System.assertEquals(false, AiService.isPaused(10));
        AiService.recordFailure(new CalloutException('timeout'), AiService.KIND_TEMPORARY);
        AiService.recordFailure(new CalloutException('x'), AiService.KIND_FILE);
        AiService.recordFailure(new CalloutException('y'), AiService.KIND_SETUP);
        System.assertEquals(true, AiService.setupAlertDue(), 'nothing logged in the last hour in this test');
        AiService.setupAlertSentInTests = true;
        System.assertEquals(false, AiService.setupAlertDue());
    }

    @isTest
    static void aiFailureMessagesAreRecognised() {
        System.assertEquals(true, AiService.isAiFailureMessage('The AI service could not read the file: Read timed out'));
        System.assertEquals(true, AiService.isAiFailureMessage('The AI service could not identify the file: x It will be retried automatically.'));
        System.assertEquals(true, AiService.isAiFailureMessage('The resume prompt returned an empty response.'));
        System.assertEquals(false, AiService.isAiFailureMessage('Could not save the records: duplicate value'));
        System.assertEquals(false, AiService.isAiFailureMessage(null));
    }

    @isTest
    static void jsonHelpersMatchTheMatchingJobs() {
        String raw = 'Here you go:\n```json\n{"score": 72, "strengths": "Apex"}\n```\nthanks';
        System.assertEquals('{"score": 72, "strengths": "Apex"}', AiService.cleanJson(raw));
        System.assertEquals(72, (Integer) AiService.parseJson(raw).get('score'));
        System.assertEquals('', AiService.cleanJson(null));
        System.assertEquals('no braces', AiService.cleanJson('no braces'));
    }
}