/**
 * Intake Configuration tab (intakeConfiguration LWC), 30-11-2026.
 *
 * One place to see and change everything that configures email ingestion:
 *   - Intake_Setting__mdt "Default"   (switches, limits, retries, acknowledgement, alerts)
 *   - Intake_Branding__mdt "Default"  (look of the acknowledgement)
 *   - Intake_Message__mdt             (wording of the acknowledgement and the failure alert)
 *   - the hourly retry job            (status, pause, resume, reschedule)
 *   - the inbound mailbox             (email service and address, through IntakeMailboxService and the Named Credential
 *                                      Intake_Self, 02-12-2026; attachment option, Apex class and run-as user stay read-only)
 * and shows health checks and the organisation-wide addresses (changed in Setup).
 *
 * Saving custom metadata: Metadata.Operations.enqueueDeployment (custom metadata cannot be changed with DML).
 * Every changed value is written to Intake_Config_Change__c first as "Applying"; IntakeConfigDeployCallback marks it
 * "Applied" or "Failed". Only users with the custom permission Manage_Intake_Configuration can change anything.
 */
public with sharing class IntakeConfigController {

    public static final String PERMISSION = 'Manage_Intake_Configuration';
    public static final String SETTING_RECORD = 'Intake_Setting.Default';
    public static final String BRANDING_RECORD = 'Intake_Branding.Default';
    @TestVisible private static Boolean permissionOverride;
    @TestVisible private static Id lastDeployId;

    // =====================================================================
    // What the tab shows
    // =====================================================================

    public class Field {
        @AuraEnabled public String apiName;
        @AuraEnabled public String record;        // 'setting' or 'branding'
        @AuraEnabled public String section;
        @AuraEnabled public String label;
        @AuraEnabled public String help;
        @AuraEnabled public String kind;          // toggle, number, text, domains, emails, choices, address, colour, url
        @AuraEnabled public Object value;
        @AuraEnabled public String defaultText;   // what blank means
        @AuraEnabled public Decimal min;
        @AuraEnabled public Decimal max;
        @AuraEnabled public String unit;
        @AuraEnabled public List<Option> options;
        @AuraEnabled public Boolean advanced = false;
    }

    public class Option {
        @AuraEnabled public String label;
        @AuraEnabled public String value;
        Option(String label, String value) { this.label = label; this.value = value; }
    }

    public class Message {
        @AuraEnabled public String key;
        @AuraEnabled public String groupName;
        @AuraEnabled public String situation;
        @AuraEnabled public String placeholders;
        @AuraEnabled public String requiredText;
        @AuraEnabled public String defaultText;
        @AuraEnabled public String customText;
        @AuraEnabled public Decimal sortOrder;
    }

    public class Check {
        @AuraEnabled public String level;   // ok, warning, error
        @AuraEnabled public String title;
        @AuraEnabled public String detail;
        @AuraEnabled public String setupUrl;
        @AuraEnabled public String section;   // tab section where it can be fixed (instead of Setup)
        Check(String level, String title, String detail, String setupUrl) {
            this.level = level; this.title = title; this.detail = detail; this.setupUrl = setupUrl;
        }
        Check inSection(String section) {
            this.section = section;
            this.setupUrl = null;
            return this;
        }
    }

    public class Config {
        @AuraEnabled public Boolean canEdit = false;
        @AuraEnabled public List<Field> fields = new List<Field>();
        @AuraEnabled public List<Message> messages = new List<Message>();
        @AuraEnabled public List<Check> checks = new List<Check>();
        @AuraEnabled public Map<String, Object> mailbox = new Map<String, Object>();
        @AuraEnabled public List<IntakeMailboxService.MailboxField> mailboxFields = new List<IntakeMailboxService.MailboxField>();
        @AuraEnabled public Map<String, Object> retryJob = new Map<String, Object>();
        @AuraEnabled public List<Map<String, Object>> activity = new List<Map<String, Object>>();
        @AuraEnabled public List<Map<String, Object>> errors = new List<Map<String, Object>>();
        @AuraEnabled public List<Intake_Config_Change__c> history = new List<Intake_Config_Change__c>();
        @AuraEnabled public Boolean applying = false;
    }

    @AuraEnabled
    public static Config getConfig() {
        Config c = new Config();
        c.canEdit = canEdit();
        Intake_Setting__mdt s = Intake_Setting__mdt.getInstance('Default');
        Intake_Branding__mdt b = Intake_Branding__mdt.getInstance('Default');
        List<OrgWideEmailAddress> owas = [SELECT Id, Address, DisplayName FROM OrgWideEmailAddress ORDER BY Address LIMIT 100];
        c.fields = buildFields(s, b, owas);
        c.messages = buildMessages();
        loadMailbox(c);
        loadRetryJob(c);
        loadActivity(c);
        c.history = [
            SELECT Id, Name, Section__c, Setting__c, Setting_Key__c, Old_Value__c, New_Value__c, Status__c,
                Result_Message__c, Change_Group__c, CreatedDate, CreatedBy.Name
            FROM Intake_Config_Change__c ORDER BY CreatedDate DESC, Name DESC LIMIT 100
        ];
        for (Intake_Config_Change__c h : c.history) {
            if (h.Status__c == 'Applying' && h.CreatedDate > Datetime.now().addMinutes(-15)) c.applying = true;
        }
        c.checks = buildChecks(s, b, owas, c);
        return c;
    }

    /** Sample acknowledgement with the saved settings, branding and wording. */
    @AuraEnabled
    public static Map<String, String> getPreview() {
        return parseEmail.previewAcknowledgement();
    }

    // =====================================================================
    // Field catalogue: plain-language labels for every setting
    // =====================================================================

    private static List<Field> buildFields(Intake_Setting__mdt s, Intake_Branding__mdt b, List<OrgWideEmailAddress> owas) {
        List<Field> out = new List<Field>();
        // ---- general
        out.add(f('setting', 'Enabled__c', 'general', 'Email ingestion is on',
            'When off, emails are still saved as intake records but nothing is processed until it is switched on again.',
            'toggle', s?.Enabled__c, null, null, null, null));
        out.add(f('setting', 'Shared_Services_Email__c', 'general', 'Use the shared AI and file services for email',
            'On: email files are read through the shared services (same templates, same results). Off: the previous code is used. '
            + 'Turn off at any time to go back.',
            'toggle', s?.Shared_Services_Email__c, 'Off', null, null, null));
        out.add(f('setting', 'Shared_Services_Creation__c', 'general', 'Use the shared services for creating candidates and JDs',
            'Resume and JD reading (all channels) and its Word text copy and locked-PDF check. Off: the previous code is used.',
            'toggle', s?.Shared_Services_Creation__c, 'Off', null, null, null));
        out.add(f('setting', 'Shared_Services_WhatsApp__c', 'general', 'Use the shared services for WhatsApp files',
            'The locked-PDF check on WhatsApp files. Off: the previous code is used.',
            'toggle', s?.Shared_Services_WhatsApp__c, 'Off', null, null, null));
        out.add(f('setting', 'Shared_Services_Matching__c', 'general', 'Use the shared AI service for matching',
            'AI fit scoring and LinkedIn comparison. Off: the previous code is used.',
            'toggle', s?.Shared_Services_Matching__c, 'Off', null, null, null));
        out.add(f('setting', 'Shared_Services_Search__c', 'general', 'Use the shared AI service for search',
            'The "ask the data" search. Off: the previous code is used.',
            'toggle', s?.Shared_Services_Search__c, 'Off', null, null, null));
        // ---- who can send
        out.add(f('setting', 'Restrict_Email_To_Internal__c', 'senders', 'Only active Salesforce users may send by email',
            'Emails from addresses that do not belong to an active Salesforce user are not processed.',
            'toggle', s?.Restrict_Email_To_Internal__c, 'Off', null, null, null));
        out.add(f('setting', 'Restrict_WhatsApp_To_Internal__c', 'senders', 'Only internal users may send by WhatsApp',
            'WhatsApp messages are accepted only from mobile numbers of internal users.',
            'toggle', s?.Restrict_WhatsApp_To_Internal__c, 'On', null, null, null));
        // ---- files and content
        Field ext = f('setting', 'Allowed_Extensions__c', 'files', 'File types that are processed',
            'Resumes and job descriptions in these formats are read. Other files are rejected and the sender is told why.',
            'choices', s?.Allowed_Extensions__c, 'PDF and DOCX', null, null, null);
        ext.options = new List<Option>{ new Option('PDF', 'pdf'), new Option('Word (DOCX)', 'docx') };
        out.add(ext);
        out.add(f('setting', 'Max_Files_Per_Email__c', 'files', 'Most files processed from one email',
            'Extra files are not processed and the sender is asked to send them in another email.',
            'number', s?.Max_Files_Per_Email__c, '10', 1, 25, 'files'));
        out.add(f('setting', 'Max_Email_File_MB__c', 'files', 'Largest file accepted by email',
            'Bigger files are rejected with a message to the sender.',
            'number', s?.Max_Email_File_MB__c, '10', 1, 25, 'MB'));
        out.add(f('setting', 'Min_Body_Length__c', 'files', 'Shortest email text read as a job description or resume',
            'An email without attachments is read only when its text has at least this many characters.',
            'number', s?.Min_Body_Length__c, '300', 50, 20000, 'characters'));
        out.add(f('setting', 'Min_Body_Length_With_Files__c', 'files', 'Shortest email text checked when files are attached',
            'When an email has files, its text is also checked as a job description if it is at least this long. 0 = never.',
            'number', s?.Min_Body_Length_With_Files__c, '800', 0, 20000, 'characters'));
        Field img = f('setting', 'Scanned_Image_Min_KB__c', 'files', 'Image size treated as a scanned document',
            'Images at least this big are treated as a scanned resume (rejected with a message). Smaller images are ignored as logos.',
            'number', s?.Scanned_Image_Min_KB__c, '150', 10, 5000, 'KB');
        img.advanced = true;
        out.add(img);
        Field fwd = f('setting', 'Forwarded_Email_Max_MB__c', 'files', 'Largest forwarded email that is opened',
            'Forwarded emails (.eml) above this size are not opened; the sender is asked to attach the files directly.',
            'number', s?.Forwarded_Email_Max_MB__c, '6', 1, 10, 'MB');
        fwd.advanced = true;
        out.add(fwd);
        out.add(f('setting', 'Max_Files_Per_Upload__c', 'files', 'Most files in one Qbay Home upload',
            'Limit for the upload screen on Qbay Home.', 'number', s?.Max_Files_Per_Upload__c, '10', 1, 10, 'files'));
        out.add(f('setting', 'Max_Upload_File_MB__c', 'files', 'Largest file in a Qbay Home upload',
            'Limit for the upload screen on Qbay Home.', 'number', s?.Max_Upload_File_MB__c, '10', 1, 10, 'MB'));
        // ---- retries
        Field ch = f('setting', 'Retry_Channels__c', 'retry', 'Retry failed files automatically for',
            'Files that failed (for example a temporary AI error) are tried again by the hourly job.',
            'choices', s?.Retry_Channels__c, 'Email', null, null, null);
        ch.options = new List<Option>{ new Option('Email', 'Email'), new Option('WhatsApp', 'WhatsApp'), new Option('Qbay Home upload', 'UI Upload') };
        out.add(ch);
        out.add(f('setting', 'AI_Fallback_Email__c', 'retry', 'Wait for the AI service when it is unavailable (email)',
            'On: when the AI service is down or slow, email files wait and are tried every hour (without using up the retries below), '
            + 'files the AI can never read are answered at once, and the team is told once if Einstein is not set up. Off: previous behaviour.',
            'toggle', s?.AI_Fallback_Email__c, 'Off', null, null, null));
        out.add(f('setting', 'AI_Wait_Hours__c', 'retry', 'Keep waiting for the AI service for',
            'After this time a waiting file is final, the sender gets the result and the team is alerted.',
            'number', s?.AI_Wait_Hours__c, '24', 1, 72, 'hours'));
        Field pause = f('setting', 'AI_Pause_Minutes__c', 'retry', 'Pause AI calls after 5 failures within',
            'Protects files during an outage: new files wait instead of failing one by one. 0 = never pause.',
            'number', s?.AI_Pause_Minutes__c, '10', 0, 60, 'minutes');
        pause.advanced = true;
        out.add(pause);
        out.add(f('setting', 'Max_Retries__c', 'retry', 'Number of automatic retries',
            'After this many retries a file stays Failed and the team is alerted.', 'number', s?.Max_Retries__c, '2', 0, 5, 'retries'));
        out.add(f('setting', 'Retry_Lookback_Days__c', 'retry', 'Stop retrying after',
            'Files older than this are not retried any more.', 'number', s?.Retry_Lookback_Days__c, '3', 1, 14, 'days'));
        Field stuck = f('setting', 'Stuck_Minutes__c', 'retry', 'Restart a file when it has not moved for',
            'A file still waiting after this time is restarted by the hourly job.', 'number', s?.Stuck_Minutes__c, '60', 15, 1440, 'minutes');
        stuck.advanced = true;
        out.add(stuck);
        Field batch = f('setting', 'Retry_Batch_Size__c', 'retry', 'Files handled per hourly run',
            'Most files the hourly job looks at in one run.', 'number', s?.Retry_Batch_Size__c, '40', 1, 200, 'files');
        batch.advanced = true;
        out.add(batch);
        out.add(f('setting', 'Retry_Run_Minute__c', 'retry', 'Hourly job runs at minute',
            'Minute of every hour when the retry job runs. After changing it, use "Apply new time" on the job card.',
            'number', s?.Retry_Run_Minute__c, '17', 0, 59, 'past the hour'));
        // ---- acknowledgement
        out.add(f('setting', 'Send_Acknowledgement__c', 'ack', 'Send a reply to the sender',
            'One summary email per email received, sent when all its files are finished.',
            'toggle', s?.Send_Acknowledgement__c, 'Off', null, null, null));
        out.add(f('setting', 'Acknowledgement_Domains__c', 'ack', 'Send replies only to these domains',
            'Senders from other domains do not get a reply. Example: quadrobay.com',
            'domains', s?.Acknowledgement_Domains__c, 'nobody', null, null, null));
        Field sender = f('setting', 'Acknowledgement_From_Address__c', 'ack', 'Send replies and alerts from',
            'An organisation-wide email address. New addresses are added and verified in Setup.',
            'address', s?.Acknowledgement_From_Address__c, 'the system user', null, null, null);
        sender.options = new List<Option>{ new Option('(the system user)', '') };
        for (OrgWideEmailAddress o : owas) sender.options.add(new Option(o.DisplayName + ' <' + o.Address + '>', o.Address));
        out.add(sender);
        // ---- alerts
        out.add(f('setting', 'Failure_Alert_Emails__c', 'alerts', 'Tell these people when a file finally fails',
            'One email per failure, after all automatic retries. A team mailbox is better than a personal address.',
            'emails', s?.Failure_Alert_Emails__c, 'no alert', null, null, null));
        // ---- wording switch
        out.add(f('setting', 'Use_Custom_Wording__c', 'wording', 'Use my wording',
            'On: emails use the wording below. Off: the built-in wording is used (turn off at any time to go back).',
            'toggle', s?.Use_Custom_Wording__c, 'Off', null, null, null));
        // ---- branding
        out.add(f('branding', 'Company_Name__c', 'branding', 'Company name',
            'Shown at the top when there is no logo.', 'text', b?.Company_Name__c, '', null, 80, null));
        out.add(f('branding', 'Logo_URL__c', 'branding', 'Logo address (https)',
            'A public https link to the logo image. It must work outside Salesforce.', 'url', b?.Logo_URL__c, 'no logo', null, 255, null));
        out.add(f('branding', 'Accent_Colour__c', 'branding', 'Accent colour',
            'Colour of the line under the logo.', 'colour', b?.Accent_Colour__c, '#EA6630', null, 7, null));
        out.add(f('branding', 'Sign_Off__c', 'branding', 'Signed by',
            'Name under "Thanks,".', 'text', b?.Sign_Off__c, 'the company name', null, 80, null));
        out.add(f('branding', 'Help_Text__c', 'branding', 'Help line',
            'Optional sentence before the sign-off, e.g. who to contact.', 'text', b?.Help_Text__c, 'none', null, 255, null));
        out.add(f('branding', 'Footer_Text__c', 'branding', 'Footer text',
            'Optional text added after the reference number.', 'text', b?.Footer_Text__c, 'none', null, 255, null));
        return out;
    }

    private static Field f(String record, String apiName, String section, String label, String help, String kind,
            Object value, String defaultText, Decimal min, Decimal max, String unit) {
        Field x = new Field();
        x.record = record; x.apiName = apiName; x.section = section; x.label = label; x.help = help; x.kind = kind;
        x.value = value; x.defaultText = defaultText; x.min = min; x.max = max; x.unit = unit;
        return x;
    }

    private static List<Message> buildMessages() {
        List<Message> out = new List<Message>();
        for (Intake_Message__mdt m : messageRows().values()) {
            Message x = new Message();
            x.key = m.DeveloperName; x.groupName = m.Group__c; x.situation = m.Situation__c; x.placeholders = m.Placeholders__c;
            x.requiredText = m.Required_Text__c; x.defaultText = m.Default_Text__c; x.customText = m.Message_Text__c;
            x.sortOrder = m.Sort_Order__c;
            out.add(x);
        }
        // sort by Sort_Order__c
        for (Integer i = 1; i < out.size(); i++) {
            Message cur = out[i];
            Integer j = i - 1;
            while (j >= 0 && (out[j].sortOrder == null ? 0 : out[j].sortOrder) > (cur.sortOrder == null ? 0 : cur.sortOrder)) {
                out[j + 1] = out[j];
                j--;
            }
            out[j + 1] = cur;
        }
        return out;
    }

    // =====================================================================
    // Read-only parts: mailbox, retry job, activity, health checks
    // =====================================================================

    private static void loadMailbox(Config c) {
        try {
            c.mailboxFields = IntakeMailboxService.fields();
            List<SObject> fns = Database.query('SELECT Id, FunctionName, IsActive, AuthorizedSenders, IsAuthenticationRequired, '
                + 'IsErrorRoutingEnabled, ErrorRoutingAddress, AttachmentOption, AuthenticationFailureAction, '
                + 'AuthorizationFailureAction FROM EmailServicesFunction WHERE FunctionName = \'Service\' LIMIT 1');
            if (fns.isEmpty()) return;
            SObject fn = fns[0];
            for (String k : new List<String>{ 'FunctionName', 'IsActive', 'AuthorizedSenders', 'IsAuthenticationRequired',
                    'IsErrorRoutingEnabled', 'ErrorRoutingAddress', 'AttachmentOption', 'AuthenticationFailureAction',
                    'AuthorizationFailureAction' }) {
                c.mailbox.put(k, fn.get(k));
            }
            List<Map<String, Object>> addresses = new List<Map<String, Object>>();
            for (SObject a : Database.query('SELECT LocalPart, EmailDomainName, IsActive, RunAsUserId, AuthorizedSenders, '
                    + 'DeveloperName FROM EmailServicesAddress WHERE FunctionId = \'' + String.escapeSingleQuotes(String.valueOf(fn.get('Id')))
                    + '\'')) {
                Map<String, Object> m = new Map<String, Object>();
                m.put('address', a.get('LocalPart') + '@' + a.get('EmailDomainName'));
                m.put('name', a.get('DeveloperName'));
                m.put('isActive', a.get('IsActive'));
                m.put('authorizedSenders', a.get('AuthorizedSenders'));
                Id runAs = (Id) a.get('RunAsUserId');
                List<User> u = [SELECT Name, IsActive FROM User WHERE Id = :runAs LIMIT 1];
                m.put('runAs', u.isEmpty() ? null : u[0].Name);
                m.put('runAsActive', u.isEmpty() ? false : u[0].IsActive);
                addresses.add(m);
            }
            c.mailbox.put('addresses', addresses);
        } catch (Exception e) {
            c.mailbox.put('error', 'The email service details could not be read: ' + e.getMessage());
        }
    }

    private static void loadRetryJob(Config c) {
        List<CronTrigger> jobs = [
            SELECT Id, State, NextFireTime, PreviousFireTime, CronExpression
            FROM CronTrigger WHERE CronJobDetail.Name = :IntakeRouter.JOB_NAME LIMIT 1
        ];
        c.retryJob.put('scheduled', !jobs.isEmpty());
        if (!jobs.isEmpty()) {
            c.retryJob.put('state', jobs[0].State);
            c.retryJob.put('nextRun', jobs[0].NextFireTime);
            c.retryJob.put('lastRun', jobs[0].PreviousFireTime);
            c.retryJob.put('cron', jobs[0].CronExpression);
        }
        c.retryJob.put('wantedCron', IntakeRouter.hourlyCron(IntakeRouter.getSettings().retryRunMinute));
    }

    private static void loadActivity(Config c) {
        for (AggregateResult r : [
            SELECT Status__c st, COUNT(Id) n FROM Service__c
            WHERE Source_Channel__c = 'Email' AND CreatedDate = LAST_N_DAYS:7 GROUP BY Status__c
        ]) {
            c.activity.add(new Map<String, Object>{ 'status' => r.get('st'), 'count' => r.get('n') });
        }
        for (Error_Log__c e : [
            SELECT Id, Name, Class_Name__c, Method_Name__c, Error_Message__c, CreatedDate
            FROM Error_Log__c WHERE Class_Name__c IN ('parseEmail', 'IntakeRouter', 'IntakeProcessor', 'IntakeText')
            ORDER BY CreatedDate DESC LIMIT 10
        ]) {
            c.errors.add(new Map<String, Object>{ 'id' => e.Id, 'name' => e.Name, 'where' => e.Class_Name__c + '.' + e.Method_Name__c,
                'message' => e.Error_Message__c, 'when' => e.CreatedDate });
        }
    }

    private static List<Check> buildChecks(Intake_Setting__mdt s, Intake_Branding__mdt b, List<OrgWideEmailAddress> owas, Config c) {
        List<Check> out = new List<Check>();
        String emailSetup = '/lightning/setup/EmailToApexFunction/home';
        if (s == null) {
            out.add(new Check('error', 'Settings record missing', 'The Intake Setting record "Default" does not exist; built-in defaults are used.', null));
            return out;
        }
        out.add(s.Enabled__c == true
            ? new Check('ok', 'Email ingestion is on', 'New emails are processed.', null)
            : new Check('warning', 'Email ingestion is off', 'Emails are saved but not processed until it is switched on.', null));
        if (c.mailbox.containsKey('IsActive')) {
            out.add(c.mailbox.get('IsActive') == true
                ? new Check('ok', 'Email service is active', 'The inbound email service "Service" accepts emails.', null).inSection('mailbox')
                : new Check('error', 'Email service is inactive', 'No emails are received. Switch it on under Inbound mailbox.', null).inSection('mailbox'));
            out.add(c.mailbox.get('IsAuthenticationRequired') == true
                ? new Check('ok', 'Sender authentication is on', 'Forged sender addresses (SPF/DKIM failures) are refused.', null).inSection('mailbox')
                : new Check('warning', 'Sender authentication is off', 'Someone could fake a company address. Switch on "Check that the '
                    + 'sender is genuine" under Inbound mailbox after the mail team confirms SPF/DKIM.', null).inSection('mailbox'));
            String routing = (String) c.mailbox.get('ErrorRoutingAddress');
            if (c.mailbox.get('IsErrorRoutingEnabled') == true && String.isNotBlank(routing) && !isCompanyAddress(routing, s)) {
                out.add(new Check('warning', 'Error emails go outside the company', 'Undeliverable emails are sent to ' + routing
                    + '. Use a team mailbox instead (Inbound mailbox).', null).inSection('mailbox'));
            }
            List<Object> addresses = (List<Object>) c.mailbox.get('addresses');
            if (addresses != null) {
                for (Object o : addresses) {
                    Map<String, Object> a = (Map<String, Object>) o;
                    if (a.get('isActive') != true) out.add(new Check('error', 'Inbound address is inactive', a.get('address') + ' does not accept emails.', null).inSection('mailbox'));
                    if (a.get('runAsActive') != true) out.add(new Check('error', 'Run-as user is inactive', 'The user the email service runs as is not active.', emailSetup));
                }
            }
        }
        out.add(c.retryJob.get('scheduled') == true
            ? (c.retryJob.get('cron') == c.retryJob.get('wantedCron')
                ? new Check('ok', 'Hourly retry job is scheduled', 'Failed files are retried automatically.', null)
                : new Check('warning', 'Retry job time differs from the setting', 'Use "Apply new time" on the job card.', null))
            : new Check('error', 'Hourly retry job is not scheduled', 'Failed files are not retried and late replies are not sent. Use "Start job".', null));
        if (s.Send_Acknowledgement__c == true && String.isNotBlank(s.Acknowledgement_From_Address__c)) {
            Boolean found = false;
            for (OrgWideEmailAddress o : owas) if (o.Address.equalsIgnoreCase(s.Acknowledgement_From_Address__c.trim())) found = true;
            out.add(found
                ? new Check('ok', 'Reply address is set up', s.Acknowledgement_From_Address__c + ' is an organisation-wide address.', null)
                : new Check('error', 'Reply address not found', s.Acknowledgement_From_Address__c + ' is not an organisation-wide address; '
                    + 'replies are sent from the system user.', '/lightning/setup/OrgWideEmailAddresses/home'));
        }
        if (String.isBlank(s.Failure_Alert_Emails__c)) {
            out.add(new Check('warning', 'Nobody is told about failed files', 'Add a team mailbox under Failure alerts.', null));
        }
        if (b != null && String.isNotBlank(b.Logo_URL__c) && b.Logo_URL__c.containsIgnoreCase('.sandbox.')) {
            out.add(new Check('warning', 'Logo link points to a sandbox', 'This link will not work in UAT or Production. Use a public logo link.', null));
        }
        return out;
    }

    private static Boolean isCompanyAddress(String address, Intake_Setting__mdt s) {
        String domain = address.substringAfterLast('@').toLowerCase().trim();
        for (String d : (s.Acknowledgement_Domains__c == null ? '' : s.Acknowledgement_Domains__c).split('[,;]+')) {
            if (String.isNotBlank(d) && d.trim().toLowerCase() == domain) return true;
        }
        return false;
    }

    // =====================================================================
    // Inbound mailbox (email service): saved through the org's own API
    // =====================================================================

    /** Whether the current user can save mailbox settings (their connection works). Read-only, no change. */
    @AuraEnabled
    public static IntakeMailboxService.Connection checkMailboxConnection() {
        return IntakeMailboxService.checkConnection();
    }

    /** Saves changed mailbox settings at once (no background deployment). Returns the change group id. */
    @AuraEnabled
    public static String saveMailbox(Map<String, Object> changes, Map<String, Object> original) {
        requireEdit();
        try {
            return IntakeMailboxService.save(changes, original, null);
        } catch (IntakeMailboxService.MailboxException e) {
            throw error(e.getMessage());
        }
    }

    // =====================================================================
    // Saving settings and branding
    // =====================================================================

    /**
     * Saves changed values of one record ('setting' or 'branding').
     * @param changes  apiName -> new value
     * @param original apiName -> value as shown when the page was loaded (someone else's change in between = refused)
     * @return the change group id
     */
    @AuraEnabled
    public static String saveFields(String record, Map<String, Object> changes, Map<String, Object> original, String section) {
        requireEdit();
        if (changes == null || changes.isEmpty()) throw error('Nothing was changed.');
        Boolean isSetting = record == 'setting';
        if (!isSetting && record != 'branding') throw error('Unknown settings record.');
        blockWhileApplying();

        Map<String, Field> defs = new Map<String, Field>();
        Intake_Setting__mdt s = Intake_Setting__mdt.getInstance('Default');
        Intake_Branding__mdt b = Intake_Branding__mdt.getInstance('Default');
        for (Field x : buildFields(s, b, [SELECT Address, DisplayName FROM OrgWideEmailAddress LIMIT 100])) {
            if (x.record == record) defs.put(x.apiName, x);
        }
        SObject current = isSetting ? (SObject) s : (SObject) b;

        Map<String, Object> clean = new Map<String, Object>();
        List<String> problems = new List<String>();
        for (String api : changes.keySet()) {
            Field def = defs.get(api);
            if (def == null) throw error('This setting cannot be changed here: ' + api);
            Object now = current == null ? null : current.get(api);
            if (original != null && original.containsKey(api) && !sameValue(original.get(api), now)) {
                throw error('"' + def.label + '" was changed by someone else since you opened this page. Please refresh and try again.');
            }
            String problem = validate(def, changes.get(api));
            if (problem != null) problems.add(problem); else clean.put(api, normalise(def, changes.get(api)));
        }
        if (!problems.isEmpty()) throw error(String.join(problems, ' '));

        // drop values that did not really change
        for (String api : new List<String>(clean.keySet())) {
            if (sameValue(clean.get(api), current == null ? null : current.get(api))) clean.remove(api);
        }
        if (clean.isEmpty()) throw error('Nothing was changed.');

        String fullName = isSetting ? SETTING_RECORD : BRANDING_RECORD;
        Metadata.CustomMetadata md = recordFor(fullName, current, isSetting ? Intake_Setting__mdt.SObjectType : Intake_Branding__mdt.SObjectType, clean);
        List<Intake_Config_Change__c> log = new List<Intake_Config_Change__c>();
        String groupId = newGroupId();
        for (String api : clean.keySet()) {
            log.add(change(groupId, section, defs.get(api).label, fullName + '.' + api,
                display(current == null ? null : current.get(api)), display(clean.get(api))));
        }
        deploy(new List<Metadata.Metadata>{ md }, log);
        return groupId;
    }

    @TestVisible
    private static String validate(Field def, Object raw) {
        String v = raw == null ? '' : String.valueOf(raw).trim();
        String name = '"' + def.label + '"';
        if (def.kind == 'number') {
            if (v == '') return null; // blank = built-in default
            Decimal d;
            try { d = Decimal.valueOf(v); } catch (Exception e) { return name + ' must be a whole number.'; }
            if (d != d.round(System.RoundingMode.DOWN)) return name + ' must be a whole number.';
            if (def.min != null && d < def.min) return name + ' must be at least ' + def.min + '.';
            if (def.max != null && d > def.max) return name + ' must be at most ' + def.max + '.';
        } else if (def.kind == 'domains') {
            for (String p : splitList(v)) {
                if (!Pattern.matches('^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$', p.toLowerCase().removeStart('@'))) {
                    return name + ': "' + p + '" is not a valid domain (example: quadrobay.com).';
                }
            }
        } else if (def.kind == 'emails') {
            for (String p : splitList(v)) {
                if (!Pattern.matches('^[A-Za-z0-9._%+\'-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}$', p)) return name + ': "' + p + '" is not a valid email address.';
            }
            if (v.length() > 255) return name + ' is too long (at most 255 characters).';
        } else if (def.kind == 'choices') {
            Set<String> allowed = new Set<String>();
            for (Option o : def.options) allowed.add(o.value.toLowerCase());
            List<String> parts = splitList(v);
            if (parts.isEmpty() && def.apiName == 'Allowed_Extensions__c') return name + ': choose at least one file type.';
            for (String p : parts) if (!allowed.contains(p.toLowerCase())) return name + ': "' + p + '" is not allowed.';
        } else if (def.kind == 'address') {
            if (v == '') return null;
            if ([SELECT COUNT() FROM OrgWideEmailAddress WHERE Address = :v] == 0) return name + ': ' + v + ' is not an organisation-wide address.';
        } else if (def.kind == 'colour') {
            if (v != '' && !Pattern.matches('^#[0-9A-Fa-f]{6}$', v)) return name + ' must look like #EA6630.';
        } else if (def.kind == 'url') {
            if (v != '' && !v.startsWithIgnoreCase('https://')) return name + ' must start with https://';
            if (v.length() > 255) return name + ' is too long (at most 255 characters).';
        } else if (def.kind == 'text') {
            if (def.max != null && v.length() > def.max) return name + ' is too long (at most ' + def.max.intValue() + ' characters).';
        }
        return null;
    }

    private static Object normalise(Field def, Object raw) {
        if (def.kind == 'toggle') return raw == true || String.valueOf(raw) == 'true';
        String v = raw == null ? '' : String.valueOf(raw).trim();
        if (def.kind == 'number') return v == '' ? null : (Object) Decimal.valueOf(v).setScale(0);
        if (def.kind == 'domains') {
            List<String> parts = new List<String>();
            for (String p : splitList(v)) parts.add(p.toLowerCase().removeStart('@'));
            return parts.isEmpty() ? null : String.join(parts, ',');
        }
        if (def.kind == 'emails' || def.kind == 'choices') {
            List<String> parts = splitList(v);
            return parts.isEmpty() ? null : String.join(parts, ',');
        }
        return v == '' ? null : v;
    }

    // =====================================================================
    // Saving wording
    // =====================================================================

    /** key -> custom text (blank = use the built-in text). */
    @AuraEnabled
    public static String saveMessages(Map<String, String> texts, Map<String, String> original) {
        requireEdit();
        if (texts == null || texts.isEmpty()) throw error('Nothing was changed.');
        blockWhileApplying();
        Map<String, Intake_Message__mdt> all = messageRows();
        List<Metadata.Metadata> records = new List<Metadata.Metadata>();
        List<Intake_Config_Change__c> log = new List<Intake_Config_Change__c>();
        List<String> problems = new List<String>();
        String groupId = newGroupId();
        for (String key : texts.keySet()) {
            Intake_Message__mdt m = all.get(key);
            if (m == null) throw error('Unknown text: ' + key);
            String now = m.Message_Text__c == null ? '' : m.Message_Text__c;
            if (original != null && original.containsKey(key) && (original.get(key) == null ? '' : original.get(key)) != now) {
                throw error('The text "' + m.Situation__c + '" was changed by someone else. Please refresh and try again.');
            }
            String v = texts.get(key) == null ? '' : texts.get(key).trim();
            if (v == (m.Default_Text__c == null ? '' : m.Default_Text__c.trim())) v = ''; // same as built-in: keep it blank
            if (v.length() > 2000) problems.add('"' + m.Situation__c + '" is too long (at most 2000 characters).');
            if (v != '' && String.isNotBlank(m.Required_Text__c) && !v.contains(m.Required_Text__c)) {
                problems.add('"' + m.Situation__c + '" must keep ' + m.Required_Text__c + '.');
            }
            for (String ph : placeholdersIn(v)) {
                if (m.Placeholders__c == null || !m.Placeholders__c.contains(ph)) {
                    problems.add('"' + m.Situation__c + '" uses ' + ph + ', which is not available here.');
                }
            }
            if (v == now) continue;
            records.add(recordFor('Intake_Message.' + key, m, Intake_Message__mdt.SObjectType,
                new Map<String, Object>{ 'Message_Text__c' => v == '' ? null : v }));
            log.add(change(groupId, 'Email wording', m.Situation__c, 'Intake_Message.' + key + '.Message_Text__c',
                now == '' ? '(built-in) ' + m.Default_Text__c : now, v == '' ? '(built-in) ' + m.Default_Text__c : v));
        }
        if (!problems.isEmpty()) throw error(String.join(problems, ' '));
        if (records.isEmpty()) throw error('Nothing was changed.');
        deploy(records, log);
        return groupId;
    }

    /** All wording records by key. SOQL, not getAll(): getAll() cuts long text fields at 255 characters. */
    private static Map<String, Intake_Message__mdt> messageRows() {
        Map<String, Intake_Message__mdt> out = new Map<String, Intake_Message__mdt>();
        for (Intake_Message__mdt m : [
            SELECT DeveloperName, MasterLabel, Message_Text__c, Default_Text__c, Group__c, Situation__c, Placeholders__c,
                Required_Text__c, Sort_Order__c
            FROM Intake_Message__mdt
        ]) {
            out.put(m.DeveloperName, m);
        }
        return out;
    }

    private static Set<String> placeholdersIn(String text) {
        Set<String> out = new Set<String>();
        Matcher mt = Pattern.compile('\\{\\d+\\}').matcher(text == null ? '' : text);
        while (mt.find()) out.add(mt.group());
        return out;
    }

    // =====================================================================
    // Restore and retry job
    // =====================================================================

    /** Puts back the old value of one history row. */
    @AuraEnabled
    public static String restoreChange(Id changeId) {
        requireEdit();
        blockWhileApplying();
        Intake_Config_Change__c h = [
            SELECT Setting_Key__c, Old_Value__c, Section__c, Setting__c FROM Intake_Config_Change__c WHERE Id = :changeId
        ];
        if (h.Setting_Key__c != null && h.Setting_Key__c.startsWith('Mailbox.')) {
            String key = h.Setting_Key__c.substringAfter('Mailbox.');
            try {
                return IntakeMailboxService.save(new Map<String, Object>{ key => IntakeMailboxService.fromDisplay(key, h.Old_Value__c) }, null, null);
            } catch (IntakeMailboxService.MailboxException e) {
                throw error(e.getMessage());
            }
        }
        if (String.isBlank(h.Setting_Key__c) || !h.Setting_Key__c.contains('__c')) throw error('This change cannot be restored here.');
        List<String> parts = h.Setting_Key__c.split('\\.');
        String fullName = parts[0] + '.' + parts[1];
        String api = parts[2];
        String oldValue = h.Old_Value__c == null ? '' : h.Old_Value__c;
        if (fullName.startsWith('Intake_Message.')) {
            if (oldValue.startsWith('(built-in) ')) oldValue = '';
            return saveMessages(new Map<String, String>{ parts[1] => oldValue }, null);
        }
        String record = fullName == SETTING_RECORD ? 'setting' : (fullName == BRANDING_RECORD ? 'branding' : null);
        if (record == null) throw error('This change cannot be restored here.');
        Object v = oldValue == '(blank)' ? null : (oldValue == 'On' ? (Object) true : (oldValue == 'Off' ? (Object) false : oldValue));
        return saveFields(record, new Map<String, Object>{ api => v }, null, h.Section__c);
    }

    /** action: 'start' (schedule at the configured minute), 'stop', 'reschedule'. */
    @AuraEnabled
    public static void retryJob(String action) {
        requireEdit();
        List<CronTrigger> jobs = [SELECT Id, CronExpression FROM CronTrigger WHERE CronJobDetail.Name = :IntakeRouter.JOB_NAME LIMIT 1];
        String before = jobs.isEmpty() ? 'Not scheduled' : 'Scheduled (' + jobs[0].CronExpression + ')';
        String cron = IntakeRouter.hourlyCron(IntakeRouter.getSettings().retryRunMinute);
        if (action == 'stop') {
            if (jobs.isEmpty()) throw error('The job is not scheduled.');
            System.abortJob(jobs[0].Id);
        } else if (action == 'start' || action == 'reschedule') {
            if (action == 'start' && !jobs.isEmpty()) throw error('The job is already scheduled.');
            if (!jobs.isEmpty()) System.abortJob(jobs[0].Id);
            System.schedule(IntakeRouter.JOB_NAME, cron, new IntakeRouter.RetryJob());
        } else {
            throw error('Unknown action.');
        }
        Intake_Config_Change__c log = change(newGroupId(), 'Retries', 'Hourly retry job', 'Job.' + IntakeRouter.JOB_NAME,
            before, action == 'stop' ? 'Not scheduled' : 'Scheduled (' + cron + ')');
        log.Status__c = 'Applied';
        insert log;
    }

    /** Sends the sample acknowledgement to the current user only. */
    @AuraEnabled
    public static String sendTestToMe() {
        Map<String, String> p = parseEmail.previewAcknowledgement();
        Messaging.SingleEmailMessage m = new Messaging.SingleEmailMessage();
        m.setTargetObjectId(UserInfo.getUserId());
        m.setSubject('[Test] ' + p.get('subject'));
        m.setHtmlBody(p.get('html'));
        m.setPlainTextBody(p.get('text'));
        m.setSaveAsActivity(false);
        m.setUseSignature(false);
        String senderAddress = IntakeRouter.getSettings().acknowledgementFromAddress;
        if (String.isNotBlank(senderAddress)) {
            List<OrgWideEmailAddress> o = [SELECT Id FROM OrgWideEmailAddress WHERE Address = :senderAddress LIMIT 1];
            if (!o.isEmpty()) m.setOrgWideEmailAddressId(o[0].Id);
        }
        if (!Test.isRunningTest()) Messaging.sendEmail(new List<Messaging.SingleEmailMessage>{ m });
        return UserInfo.getUserEmail();
    }

    // =====================================================================
    // Helpers
    // =====================================================================

    public static Boolean canEdit() {
        if (permissionOverride != null) return permissionOverride;
        return FeatureManagement.checkPermission(PERMISSION);
    }

    private static void requireEdit() {
        if (!canEdit()) throw error('You can view these settings but not change them. Ask an administrator for the "Manage Intake Configuration" permission.');
    }

    /** One save at a time: a second save while the first is still being applied could overwrite it. */
    private static void blockWhileApplying() {
        Datetime since = Datetime.now().addMinutes(-15);
        if ([SELECT COUNT() FROM Intake_Config_Change__c WHERE Status__c = 'Applying' AND CreatedDate > :since] > 0) {
            throw error('A previous change is still being applied. Please wait a moment and refresh.');
        }
    }

    /** Full record for deployment: every custom field with its current value, then the changes on top. */
    private static Metadata.CustomMetadata recordFor(String fullName, SObject current, Schema.SObjectType type, Map<String, Object> changes) {
        Metadata.CustomMetadata md = new Metadata.CustomMetadata();
        md.fullName = fullName;
        md.label = current == null ? fullName.substringAfter('.') : String.valueOf(current.get('MasterLabel'));
        for (Schema.SObjectField sf : type.getDescribe().fields.getMap().values()) {
            String api = sf.getDescribe().getName();
            if (!api.endsWith('__c')) continue;
            Metadata.CustomMetadataValue v = new Metadata.CustomMetadataValue();
            v.field = api;
            v.value = changes.containsKey(api) ? changes.get(api) : (current == null ? null : current.get(api));
            md.values.add(v);
        }
        return md;
    }

    /**
     * Starts the deployment, then writes the history rows in a separate job: a deployment request is a setup record,
     * and Salesforce refuses setup and normal records in one transaction (mixed DML). The callback carries a copy of
     * the rows too, so the history is complete whichever finishes first.
     */
    private static void deploy(List<Metadata.Metadata> records, List<Intake_Config_Change__c> log) {
        String groupId = log.isEmpty() ? newGroupId() : log[0].Change_Group__c;
        for (Intake_Config_Change__c c : log) c.Status__c = 'Applying';
        Metadata.DeployContainer container = new Metadata.DeployContainer();
        for (Metadata.Metadata r : records) container.addMetadata(r);
        if (Test.isRunningTest()) {
            // tests cannot start a real deployment: write the rows directly (no setup record, so no mixed DML)
            insert log;
            return;
        }
        Id jobId = Metadata.Operations.enqueueDeployment(container, new IntakeConfigDeployCallback(groupId, log));
        lastDeployId = jobId;
        for (Intake_Config_Change__c c : log) c.Deploy_Job_Id__c = jobId;
        System.enqueueJob(new IntakeConfigDeployCallback.LogWriter(groupId, log));
    }

    private static Intake_Config_Change__c change(String groupId, String section, String setting, String key, String oldValue, String newValue) {
        return new Intake_Config_Change__c(Change_Group__c = groupId, Section__c = section == null ? null : section.left(80),
            Setting__c = setting == null ? null : setting.left(255), Setting_Key__c = key.left(255),
            Old_Value__c = oldValue == null ? null : oldValue.left(5000), New_Value__c = newValue == null ? null : newValue.left(5000));
    }

    @TestVisible
    private static String display(Object v) {
        if (v == null || String.valueOf(v) == '') return '(blank)';
        if (v instanceof Boolean) return ((Boolean) v) ? 'On' : 'Off';
        if (v instanceof Decimal) return String.valueOf(((Decimal) v).setScale(0));
        return String.valueOf(v);
    }

    @TestVisible
    private static Boolean sameValue(Object a, Object b) {
        String x = a == null ? '' : String.valueOf(a).trim();
        String y = b == null ? '' : String.valueOf(b).trim();
        if (a instanceof Boolean || b instanceof Boolean) return (a == true || x == 'true') == (b == true || y == 'true');
        try { if (x != '' && y != '') return Decimal.valueOf(x) == Decimal.valueOf(y); } catch (Exception e) { /* not numbers */ }
        return x == y;
    }

    private static List<String> splitList(String raw) {
        List<String> out = new List<String>();
        if (String.isBlank(raw)) return out;
        for (String p : raw.split('[,;\\s]+')) if (String.isNotBlank(p)) out.add(p.trim());
        return out;
    }

    private static String newGroupId() {
        return EncodingUtil.convertToHex(Crypto.generateAesKey(128)).left(16);
    }

    private static AuraHandledException error(String message) {
        AuraHandledException e = new AuraHandledException(message);
        e.setMessage(message);
        return e;
    }
}