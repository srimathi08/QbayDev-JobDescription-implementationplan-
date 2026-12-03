/**
 * LinkedIn fetch (02-12-2026): turns the JSON sent by the Qbay Chrome extension into candidate fields,
 * and the saved fields back into a JobMatchEngine.PersonProfile so the same quick fit rules can score it.
 * Reads nothing from LinkedIn itself and changes no existing matching logic.
 */
public with sharing class LinkedInProfileMapper {

    public class Role {
        public String title;
        public String company;
        public String dates;
        public String location;
        public String description;
    }

    public class School {
        public String school;
        public String degree;
        public String dates;
    }

    public class Profile {
        public String profileUrl;
        public String name;
        public String headline;
        public String location;
        public String about;
        public List<Role> experience = new List<Role>();
        public List<School> education = new List<School>();
        public List<String> skills = new List<String>();
        public String extractorVersion;
    }

    public class ProfileException extends Exception {}

    /** Parses the extension JSON. Throws ProfileException when it holds nothing usable. */
    public static Profile parse(String json) {
        if (String.isBlank(json)) throw new ProfileException('No LinkedIn data was received.');
        Profile p;
        try {
            p = (Profile) System.JSON.deserialize(json, Profile.class);
        } catch (Exception e) {
            throw new ProfileException('The LinkedIn data could not be read: ' + e.getMessage());
        }
        if (p.experience == null) p.experience = new List<Role>();
        if (p.education == null) p.education = new List<School>();
        if (p.skills == null) p.skills = new List<String>();
        if (String.isBlank(p.name) && String.isBlank(p.headline) && p.experience.isEmpty()) {
            throw new ProfileException('The LinkedIn page did not show a profile (no name, headline or experience).');
        }
        return p;
    }

    /** Canonical profile URL: https://www.linkedin.com/in/<slug>, or null when it is not a profile URL. */
    public static String canonicalUrl(String url) {
        if (String.isBlank(url)) return null;
        Matcher m = Pattern.compile('(?i)^https?://([a-z]{2,3}\\.)?(www\\.)?linkedin\\.com/in/([^/?#\\s]+)').matcher(url.trim());
        if (!m.find()) return null;
        return 'https://www.linkedin.com/in/' + EncodingUtil.urlDecode(m.group(3), 'UTF-8').toLowerCase() ;
    }

    public static String experienceText(Profile p) {
        List<String> lines = new List<String>();
        for (Role r : p.experience) {
            lines.add(joinParts(new List<String>{ r.title, r.company, r.dates, r.location }, ' | '));
        }
        return lines.isEmpty() ? null : String.join(lines, '\n');
    }

    public static String educationText(Profile p) {
        List<String> lines = new List<String>();
        for (School s : p.education) {
            lines.add(joinParts(new List<String>{ s.degree, s.school, s.dates }, ' | '));
        }
        return lines.isEmpty() ? null : String.join(lines, '\n');
    }

    public static String skillsText(Profile p) {
        List<String> clean = new List<String>();
        Set<String> seen = new Set<String>();
        for (String s : p.skills) {
            if (String.isBlank(s)) continue;
            String t = s.trim().left(80);
            if (seen.add(t.toLowerCase())) clean.add(t);
        }
        return clean.isEmpty() ? null : String.join(clean, ', ');
    }

    /** SHA-256 of what matters for scoring, so an unchanged profile is not scored again. */
    public static String hashOf(Profile p) {
        String basis = String.join(new List<String>{
            nz(p.headline), nz(p.location), nz(experienceText(p)), nz(educationText(p)), nz(skillsText(p)), nz(p.about)
        }, '\n#\n');
        return EncodingUtil.convertToHex(Crypto.generateDigest('SHA-256', Blob.valueOf(basis)));
    }

    /** Writes the profile onto the candidate. Never touches resume fields. */
    public static void applyTo(Account a, Profile p) {
        a.LinkedIn_Headline__c = left(p.headline, 255);
        a.LinkedIn_Experience__c = left(experienceText(p), 32768);
        a.LinkedIn_Education__c = left(educationText(p), 8000);
        a.LinkedIn_Skills__c = left(skillsText(p), 8000);
        a.LinkedIn_Profile_Json__c = left(System.JSON.serialize(p), 131072);
        a.LinkedIn_Data_Hash__c = hashOf(p);
    }

    /** Rebuilds the profile from the saved fields (JSON first, plain fields as fallback). */
    public static Profile fromAccount(Account a) {
        Profile p = null;
        if (String.isNotBlank(a.LinkedIn_Profile_Json__c)) {
            try { p = parse(a.LinkedIn_Profile_Json__c); } catch (Exception e) { p = null; }
        }
        if (p == null) {
            p = new Profile();
            p.headline = a.LinkedIn_Headline__c;
            for (String s : JobMatchEngine.splitList(a.LinkedIn_Skills__c)) p.skills.add(s);
        }
        return p;
    }

    /** LinkedIn data as a matching profile, scored by the unchanged JobMatchEngine.quickFit. */
    public static JobMatchEngine.PersonProfile toPerson(Id accountId, Profile p) {
        JobMatchEngine.PersonProfile person = new JobMatchEngine.PersonProfile();
        person.id = accountId;
        String currentTitle = p.experience.isEmpty() ? null : p.experience[0].title;
        person.designation = String.isNotBlank(currentTitle) ? currentTitle.left(200) : left(p.headline, 200);
        Integer years = yearsOfExperience(p);
        if (years != null) {
            person.years = years;
            person.yearsText = years + (years == 1 ? ' year' : ' years');
        }
        person.location = p.location;
        for (String s : p.skills) {
            if (String.isBlank(s)) continue;
            String key = JobMatchEngine.norm(s);
            if (String.isBlank(key) || person.skillKeys.contains(key)) continue;
            person.skillKeys.add(key);
            person.skillLabels.add(s.trim());
        }
        List<String> proj = new List<String>();
        for (Role r : p.experience) proj.add(joinParts(new List<String>{ r.title, r.description }, ': '));
        person.projectSkills = left(String.join(proj, ', '), 1500);
        person.summary = left(joinParts(new List<String>{ p.headline, p.about }, '. '), 3000);
        person.corpus = ' ' + JobMatchEngine.norm(String.join(person.skillLabels, ' , ') + ' , '
            + person.projectSkills + ' , ' + nz(person.designation) + ' , ' + person.summary) + ' ';
        return person;
    }

    /** Years from the earliest start year in the experience dates to today (LinkedIn shows "Jan 2019 - Present"). */
    public static Integer yearsOfExperience(Profile p) {
        Integer earliest = null;
        Integer thisYear = Date.today().year();
        Pattern yr = Pattern.compile('\\b(19[6-9]\\d|20\\d\\d)\\b');
        for (Role r : p.experience) {
            if (String.isBlank(r.dates)) continue;
            Matcher m = yr.matcher(r.dates);
            if (m.find()) {
                Integer y = Integer.valueOf(m.group(1));
                if (y <= thisYear && (earliest == null || y < earliest)) earliest = y;
            }
        }
        return earliest == null ? null : Math.max(0, thisYear - earliest);
    }

    /** True when the LinkedIn name and the candidate name share at least one word of 3+ letters. */
    public static Boolean sameName(String accountName, String linkedInName) {
        if (String.isBlank(accountName) || String.isBlank(linkedInName)) return true;
        Set<String> a = new Set<String>(accountName.toLowerCase().replaceAll('[^a-z ]', ' ').split('\\s+'));
        for (String w : linkedInName.toLowerCase().replaceAll('[^a-z ]', ' ').split('\\s+')) {
            if (w.length() >= 3 && a.contains(w)) return true;
        }
        return false;
    }

    static String joinParts(List<String> parts, String sep) {
        List<String> out = new List<String>();
        for (String s : parts) if (String.isNotBlank(s)) out.add(s.replaceAll('\\s+', ' ').trim());
        return String.join(out, sep);
    }

    static String left(String s, Integer n) {
        return s == null ? null : s.left(n);
    }

    static String nz(String s) {
        return s == null ? '' : s;
    }
}
