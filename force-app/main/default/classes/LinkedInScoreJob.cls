/**
 * LinkedIn fetch (02-12-2026): scores one candidate's LinkedIn profile against the jobs they are already
 * matched to, compares it with the resume score and writes the verdict on Job_Match__c.
 *
 *  LinkedIn quick fit  = JobMatchEngine.quickFit (unchanged rules) on the LinkedIn profile
 *  LinkedIn AI fit     = prompt Qbay_Job_Fit, only when LinkedIn quick fit >= JobMatchEngine.AI_MIN_QUICK, top MAX_AI_JOBS jobs
 *  LinkedIn match      = JobMatchEngine.blend(quick, AI)
 *  Comparison          = prompt Qbay_Profile_Compare (JD-relevant items + factual contradictions)
 *  Verified score / verdict = verdict() below (Apex rules, not AI)
 *
 * Only the new LinkedIn/verdict fields are written; Match_Score__c and the resume scores are never changed.
 */
public with sharing class LinkedInScoreJob implements Queueable, Database.AllowsCallouts {

    public static final Integer MAX_JOBS = 20;
    public static final Integer MAX_AI_JOBS = 5;
    public static final Integer CLOSE_GAP = 10;
    public static final String FIT_TEMPLATE = 'Qbay_Job_Fit';
    public static final String COMPARE_TEMPLATE = 'Qbay_Profile_Compare';

    @TestVisible static String mockFit;
    @TestVisible static String mockCompare;

    final Id accountId;

    public LinkedInScoreJob(Id accountId) {
        this.accountId = accountId;
    }

    public void execute(QueueableContext ctx) {
        run(accountId);
    }

    public class Verdict {
        public String verdict;
        public Integer verified;
        public Verdict(String verdict, Integer verified) {
            this.verdict = verdict;
            this.verified = verified;
        }
    }

    /**
     * resume = Match_Score__c (resume), linkedIn = LinkedIn match score.
     *  contradiction        -> Mismatch, the lower score
     *  gap within 10        -> Consistent, average
     *  resume higher by >10 -> Resume overstated, LinkedIn + 30% of the gap
     *  LinkedIn higher >10  -> LinkedIn stronger, resume + 50% of the gap
     */
    public static Verdict verdict(Decimal resume, Decimal linkedIn, Boolean contradiction) {
        if (linkedIn == null) return new Verdict('Unverified', resume == null ? null : resume.intValue());
        Integer l = linkedIn.intValue();
        if (resume == null) return new Verdict('Consistent', l);
        Integer r = resume.intValue();
        if (contradiction == true) return new Verdict('Mismatch', Math.min(r, l));
        Integer gap = r - l;
        if (Math.abs(gap) <= CLOSE_GAP) return new Verdict('Consistent', Math.round((r + l) / 2.0));
        if (gap > 0) return new Verdict('Resume overstated', l + Math.round(gap * 0.3));
        return new Verdict('LinkedIn stronger', r + Math.round((l - r) * 0.5));
    }

    public static void run(Id accountId) {
        List<Account> accs = [
            SELECT Id, Name, LinkedIn_Status__c, LinkedIn_Headline__c, LinkedIn_Skills__c, LinkedIn_Profile_Json__c,
                   LinkedIn_Experience__c, LinkedIn_Education__c
            FROM Account WHERE Id = :accountId LIMIT 1
        ];
        if (accs.isEmpty() || accs[0].LinkedIn_Status__c != 'Captured') return;
        Account a = accs[0];

        LinkedInProfileMapper.Profile profile = LinkedInProfileMapper.fromAccount(a);
        JobMatchEngine.PersonProfile liPerson = LinkedInProfileMapper.toPerson(a.Id, profile);
        String liText = JobMatchEngine.personText(liPerson);
        // employment lines without the role descriptions (LinkedIn_Experience__c holds them since 03-12-2026)
        String liExperience = LinkedInProfileMapper.experienceText(profile);
        String liFacts = factsText(liExperience != null ? liExperience : a.LinkedIn_Experience__c, a.LinkedIn_Education__c);

        // resume side: the same summary the matching engine uses (null when the candidate is outside the pool)
        String resumeText = null;
        List<Account> pool = JobMatchEngine.queryPeople(new Set<Id>{ accountId });
        if (!pool.isEmpty()) resumeText = JobMatchEngine.personText(JobMatchEngine.personProfile(pool[0]));
        String resumeFacts = resumeFacts(accountId);

        List<Job_Match__c> matches = [
            SELECT Id, Opportunity_Name__c, Match_Score__c
            FROM Job_Match__c
            WHERE Candidate_Name__c = :accountId
            ORDER BY Match_Score__c DESC NULLS LAST
            LIMIT :MAX_JOBS
        ];
        if (matches.isEmpty()) return;
        Set<Id> jobIds = new Set<Id>();
        for (Job_Match__c m : matches) jobIds.add(m.Opportunity_Name__c);
        Map<Id, JobMatchEngine.JobProfile> jobs = new Map<Id, JobMatchEngine.JobProfile>();
        for (Opportunity o : JobMatchEngine.queryJobs(jobIds, false)) jobs.put(o.Id, JobMatchEngine.jobProfile(o));

        // all callouts first, one update at the end
        List<Job_Match__c> updates = new List<Job_Match__c>();
        Integer aiJobs = 0;
        for (Job_Match__c m : matches) {
            JobMatchEngine.JobProfile job = jobs.get(m.Opportunity_Name__c);
            if (job == null) continue;
            Job_Match__c u = new Job_Match__c(Id = m.Id, LinkedIn_Scored_On__c = Datetime.now());
            List<String> reasons = new List<String>();

            JobMatchEngine.QuickFit qf = JobMatchEngine.quickFit(job, liPerson);
            u.LinkedIn_Quick_Fit__c = qf.total;
            Decimal ai = null;
            Boolean contradiction = false;
            String jobText = JobMatchEngine.jobText(job);

            if (qf.total >= JobMatchEngine.AI_MIN_QUICK && aiJobs < MAX_AI_JOBS) {
                aiJobs++;
                try {
                    Map<String, Object> fit = parseJson(callPrompt(FIT_TEMPLATE, new Map<String, String>{
                        'Input:job' => jobText, 'Input:candidate' => liText }, mockFit));
                    ai = Math.max(0, Math.min(100, Integer.valueOf(String.valueOf(fit.get('score')).replaceAll('[^0-9]', ''))));
                } catch (Exception e) {
                    reasons.add('LinkedIn AI fit failed: ' + e.getMessage().left(120));
                }
                if (resumeText != null) {
                    try {
                        Map<String, Object> cmp = parseJson(callPrompt(COMPARE_TEMPLATE, new Map<String, String>{
                            'Input:job' => jobText,
                            'Input:resume' => (resumeText + '\n' + resumeFacts).trim(),
                            'Input:linkedin' => (liText + '\n' + liFacts).trim() }, mockCompare));
                        contradiction = addReasons(cmp, reasons);
                    } catch (Exception e) {
                        reasons.add('Comparison failed: ' + e.getMessage().left(120));
                    }
                }
            } else if (qf.total < JobMatchEngine.AI_MIN_QUICK) {
                reasons.add('LinkedIn quick fit ' + qf.total + ' is below ' + JobMatchEngine.AI_MIN_QUICK + ', so no AI check.');
            }
            if (!qf.missing.isEmpty()) reasons.add('Not on LinkedIn: ' + String.join(qf.missing, ', '));

            u.LinkedIn_AI_Fit__c = ai;
            u.LinkedIn_Match_Score__c = JobMatchEngine.blend(qf.total, ai);
            Verdict v = verdict(m.Match_Score__c, u.LinkedIn_Match_Score__c, contradiction);
            u.Score_Verdict__c = v.verdict;
            u.Verified_Score__c = v.verified;
            u.Verdict_Reasons__c = String.join(reasons, '\n').left(8000);
            updates.add(u);
        }
        if (!updates.isEmpty()) Database.update(updates, false);
    }

    /** Adds the comparison items to reasons; returns true when there is a factual contradiction. */
    @TestVisible
    static Boolean addReasons(Map<String, Object> cmp, List<String> reasons) {
        Boolean contradiction = false;
        Object contra = cmp.get('contradictions');
        if (contra instanceof List<Object>) {
            for (Object c : (List<Object>) contra) {
                String t = String.valueOf(c);
                if (String.isNotBlank(t) && t.trim().toLowerCase() != 'none') {
                    reasons.add('Conflict: ' + t.trim().left(200));
                    contradiction = true;
                }
            }
        }
        Object items = cmp.get('items');
        if (items instanceof List<Object>) {
            List<String> resumeOnly = new List<String>();
            List<String> linkedInOnly = new List<String>();
            for (Object o : (List<Object>) items) {
                if (!(o instanceof Map<String, Object>)) continue;
                Map<String, Object> it = (Map<String, Object>) o;
                String name = String.valueOf(it.get('item'));
                String status = String.valueOf(it.get('status'));
                if (String.isBlank(name) || status == null) continue;
                if (status == 'resume_only') resumeOnly.add(name);
                else if (status == 'linkedin_only') linkedInOnly.add(name);
            }
            if (!resumeOnly.isEmpty()) reasons.add('Resume only: ' + String.join(resumeOnly, ', '));
            if (!linkedInOnly.isEmpty()) reasons.add('LinkedIn only: ' + String.join(linkedInOnly, ', '));
        }
        return contradiction;
    }

    static String factsText(String experience, String education) {
        List<String> out = new List<String>();
        if (String.isNotBlank(experience)) out.add('Employment history:\n' + experience.left(2500));
        if (String.isNotBlank(education)) out.add('Education:\n' + education.left(800));
        return String.join(out, '\n');
    }

    /** Employers and education from the resume fields, for the contradiction check. */
    static String resumeFacts(Id accountId) {
        List<Account> rows = [
            SELECT Current_Organization__c, Past_Companies__c, Degree__c, College_Name__c, Years_of_Experience__c
            FROM Account WHERE Id = :accountId LIMIT 1
        ];
        if (rows.isEmpty()) return '';
        Account r = rows[0];
        List<String> out = new List<String>();
        if (String.isNotBlank(r.Current_Organization__c)) out.add('Current employer: ' + r.Current_Organization__c.left(200));
        if (String.isNotBlank(r.Past_Companies__c)) out.add('Past employers: ' + r.Past_Companies__c.left(1000));
        if (String.isNotBlank(r.Degree__c) || String.isNotBlank(r.College_Name__c)) {
            out.add('Education: ' + (String.isBlank(r.Degree__c) ? '' : r.Degree__c) + ' ' + (String.isBlank(r.College_Name__c) ? '' : r.College_Name__c));
        }
        return String.join(out, '\n');
    }

    @TestVisible
    static String callPrompt(String template, Map<String, String> params, String mock) {
        if (IntakeRouter.getSettings().sharedServicesMatching) {
            // P12 (07-12-2026): same template, inputs and empty-answer message through the shared AiService
            AiService.Request r = new AiService.Request(template);
            for (String k : params.keySet()) r.input(k, params.get(k));
            r.emptyMessage = 'The AI returned an empty answer.';
            r.mock = mock;
            r.source = 'LinkedInScoreJob';
            return AiService.call(r);
        }
        ConnectApi.EinsteinPromptTemplateGenerationsInput input = new ConnectApi.EinsteinPromptTemplateGenerationsInput();
        input.inputParams = new Map<String, ConnectApi.WrappedValue>();
        for (String k : params.keySet()) {
            ConnectApi.WrappedValue w = new ConnectApi.WrappedValue();
            w.value = params.get(k);
            input.inputParams.put(k, w);
        }
        input.additionalConfig = new ConnectApi.EinsteinLlmAdditionalConfigInput();
        input.isPreview = false;
        ConnectApi.EinsteinPromptTemplateGenerationsRepresentation out = Test.isRunningTest()
            ? CandidateCreationPrompt.fakeOutput(mock)
            : ConnectApi.EinsteinLLM.generateMessagesForPromptTemplate(template, input);
        return CandidateCreationPrompt.textOf(out, 'The AI returned an empty answer.');
    }

    @TestVisible
    static Map<String, Object> parseJson(String s) {
        if (IntakeRouter.getSettings().sharedServicesMatching) return AiService.parseJson(s);
        String t = s == null ? '' : s.replace('```json', '').replace('```', '').trim();
        Integer a = t.indexOf('{');
        Integer b = t.lastIndexOf('}');
        if (a >= 0 && b > a) t = t.substring(a, b + 1);
        return (Map<String, Object>) JSON.deserializeUntyped(t);
    }
}