/**
 * Runs the JD_Prompt template on a Service__c (its attachments + email body).
 * generate()             -> raw AI JSON (used by IntakeProcessor, the UI upload path)
 * getJDPromptResponses() -> legacy invocable entry point kept for the email / WhatsApp paths
 */
public without sharing class JobDescriptionCreationPrompt {

    public static final String TEMPLATE = 'JD_Prompt';

    @TestVisible private static String mockResponse;

    public class InputWrapper {
        @InvocableVariable(required=true)
        public Id recordId;
    }

    public static String generate(Id serviceId) {
        if (serviceId == null) throw new IllegalArgumentException('No upload record was given to the JD prompt.');

        if (Test.isRunningTest() && mockResponse == null) return null;
        // P12 (07-12-2026, switch retired 08-12-2026): the AI call goes through the shared AiService
        AiService.Request r = new AiService.Request(TEMPLATE)
            .input('Input:Document', new Map<String, String>{ 'id' => serviceId });
        r.applicationName = 'PromptBuilderPreview';
        r.emptyMessage = 'The JD prompt returned an empty response.';
        r.mock = mockResponse;
        r.source = 'JobDescriptionCreationPrompt';
        return AiService.call(r);
    }

    @InvocableMethod(label='Generate JD Prompt Responses')
    public static List<String> getJDPromptResponses(List<InputWrapper> inputs) {
        if (inputs == null || inputs.isEmpty()) return new List<String>();
        Id recordId = inputs[0] != null ? inputs[0].recordId : null;
        if (recordId == null) throw new AuraHandledException('No recordId provided to Prompt.');
        try {
            String promptResult = generate(recordId);
            if (String.isBlank(promptResult)) throw new AuraHandledException('No response generated from Prompt Builder.');
            return JobDescriptionCreationController.createJobDescriptions(promptResult, recordId);
        } catch (AuraHandledException ahe) {
            throw ahe;
        } catch (Exception e) {
            UtilityClass.createElog(e, 'JobDescriptionCreationPrompt', 'getJDPromptResponses');
            throw new AuraHandledException('Error in JD Prompt: ' + e.getMessage());
        }
    }
}