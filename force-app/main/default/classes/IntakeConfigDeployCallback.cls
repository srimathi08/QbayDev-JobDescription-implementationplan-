/**
 * Runs when a change saved on the Intake Configuration tab has been applied by Salesforce (custom metadata deployment).
 * Marks the matching Intake_Config_Change__c rows Applied or Failed, with the reason in plain words.
 *
 * Why the history rows are written outside the save transaction: starting a deployment creates a setup record
 * (DeployRequest), and Salesforce does not allow setup and normal records in one transaction ("mixed DML").
 * So the controller starts the deployment and hands the rows to LogWriter (a separate job). This callback also
 * carries a copy of the rows: whichever runs first writes them, so the history is complete in either order.
 */
public without sharing class IntakeConfigDeployCallback implements Metadata.DeployCallback {

    private String groupId;
    private List<Intake_Config_Change__c> rows;

    public IntakeConfigDeployCallback() {
    }

    public IntakeConfigDeployCallback(String groupId, List<Intake_Config_Change__c> rows) {
        this.groupId = groupId;
        this.rows = rows;
    }

    public void handleResult(Metadata.DeployResult result, Metadata.DeployCallbackContext context) {
        try {
            apply(result, groupId, rows);
        } catch (Exception e) {
            UtilityClass.createElog(e, 'IntakeConfigDeployCallback', 'handleResult');
        }
    }

    @TestVisible
    private static void apply(Metadata.DeployResult result) {
        apply(result, null, null);
    }

    @TestVisible
    private static void apply(Metadata.DeployResult result, String groupId, List<Intake_Config_Change__c> copies) {
        if (result == null) return;
        Boolean ok = result.status == Metadata.DeployStatus.Succeeded;
        String message = ok ? null : describe(result);
        String status = ok ? 'Applied' : 'Failed';

        List<Intake_Config_Change__c> found = existing(result.id, groupId);
        if (!found.isEmpty()) {
            for (Intake_Config_Change__c r : found) {
                if (r.Status__c != 'Applying') continue;
                r.Status__c = status;
                r.Result_Message__c = message;
            }
            update found;
            return;
        }
        // the log job has not written the rows yet: write them now, already final (the log job then skips them)
        if (copies == null || copies.isEmpty()) return;
        List<Intake_Config_Change__c> toInsert = new List<Intake_Config_Change__c>();
        for (Intake_Config_Change__c c : copies) {
            Intake_Config_Change__c n = c.clone(false, true, false, false);
            n.Status__c = status;
            n.Result_Message__c = message;
            if (n.Deploy_Job_Id__c == null && result.id != null) n.Deploy_Job_Id__c = result.id;
            toInsert.add(n);
        }
        insert toInsert;
    }

    private static List<Intake_Config_Change__c> existing(String jobId, String groupId) {
        if (String.isNotBlank(groupId)) {
            return [SELECT Id, Status__c FROM Intake_Config_Change__c WHERE Change_Group__c = :groupId];
        }
        if (String.isBlank(jobId)) return new List<Intake_Config_Change__c>();
        List<Intake_Config_Change__c> rows = [SELECT Id, Status__c FROM Intake_Config_Change__c WHERE Deploy_Job_Id__c = :jobId];
        if (rows.isEmpty() && jobId.length() == 18) {
            String shortId = jobId.left(15);
            rows = [SELECT Id, Status__c FROM Intake_Config_Change__c WHERE Deploy_Job_Id__c = :shortId];
        }
        return rows;
    }

    private static String describe(Metadata.DeployResult result) {
        List<String> parts = new List<String>();
        if (result.errorMessage != null) parts.add(result.errorMessage);
        if (result.details != null && result.details.componentFailures != null) {
            for (Metadata.DeployMessage m : result.details.componentFailures) {
                parts.add(m.fullName + ': ' + m.problem);
            }
        }
        String text = parts.isEmpty() ? 'Salesforce could not apply the change (status ' + result.status + ').' : String.join(parts, ' ');
        return text.left(5000);
    }

    /** Writes the "Applying" history rows in their own transaction (see the class comment). */
    public class LogWriter implements Queueable {
        private String groupId;
        private List<Intake_Config_Change__c> rows;

        public LogWriter(String groupId, List<Intake_Config_Change__c> rows) {
            this.groupId = groupId;
            this.rows = rows;
        }

        public void execute(QueueableContext ctx) {
            try {
                // the deploy callback was faster and already wrote the final rows
                if ([SELECT COUNT() FROM Intake_Config_Change__c WHERE Change_Group__c = :groupId] > 0) return;
                insert rows;
            } catch (Exception e) {
                UtilityClass.createElog(e, 'IntakeConfigDeployCallback', 'LogWriter');
            }
        }
    }
}