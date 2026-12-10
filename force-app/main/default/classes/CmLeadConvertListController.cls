/**
 * 10-12-2026 (L2): the "Convert to candidate / client" button on the standard Leads list.
 * Takes the ticked leads (not yet converted, at most 50) and opens Candidate Matching with them, where each one
 * goes through the Candidate Matching convert (account, contact and job opportunity).
 */
public with sharing class CmLeadConvertListController {
    static final Integer MAX_LEADS = 50;
    final ApexPages.StandardSetController setCtl;

    public CmLeadConvertListController(ApexPages.StandardSetController setCtl) {
        this.setCtl = setCtl;
    }

    /** ids of the ticked leads that can still be converted */
    public List<Id> getLeadIds() {
        Set<Id> picked = new Set<Id>();
        for (SObject s : setCtl.getSelected()) picked.add(s.Id);
        List<Id> ids = new List<Id>();
        if (picked.isEmpty()) return ids;
        try {
            for (Lead l : [SELECT Id FROM Lead WHERE Id IN :picked AND IsConverted = FALSE ORDER BY Name LIMIT :MAX_LEADS]) ids.add(l.Id);
        } catch (Exception e) {
            UtilityClass.createElog(e, 'CmLeadConvertListController', 'getLeadIds');
        }
        return ids;
    }
    public Integer getPickedCount() {
        return setCtl.getSelected().size();
    }
    /** Candidate Matching with the leads to convert */
    public String getTargetUrl() {
        List<Id> ids = getLeadIds();
        if (ids.isEmpty()) return '';
        return '/lightning/n/Candidate_Matching?c__leads=' + String.join(ids, ',');
    }
}
