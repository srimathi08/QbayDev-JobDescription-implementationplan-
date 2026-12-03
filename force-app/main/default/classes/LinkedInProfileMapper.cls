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

    /** Extension 1.2.0 (03-12-2026): Licenses & certifications. */
    public class Cert {
        public String name;
        public String issuer;
        public String dates;
    }

    /** Extension 1.2.0 (03-12-2026): Projects. skills = "Apex, LWC". */
    public class Project {
        public String name;
        public String dates;
        public String description;
        public String skills;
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
        public List<Cert> certifications = new List<Cert>();
        public List<Project> projects = new List<Project>();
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
        if (p.certifications == null) p.certifications = new List<Cert>();
        if (p.projects == null) p.projects = new List<Project>();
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

    /** One line per role for the LinkedIn Experience field, with the role description (03-12-2026). */
    public static String experienceDisplay(Profile p) {
        List<String> lines = new List<String>();
        for (Role r : p.experience) {
            String line = joinParts(new List<String>{ r.title, r.company, r.dates, r.location }, ' | ');
            if (String.isNotBlank(r.description)) line += '\n    ' + r.description.replaceAll('\\s+', ' ').trim();
            lines.add(line);
        }
        return lines.isEmpty() ? null : String.join(lines, '\n');
    }

    public static String certificationsText(Profile p) {
        List<String> lines = new List<String>();
        for (Cert c : p.certifications) {
            if (c == null || String.isBlank(c.name)) continue;
            lines.add(joinParts(new List<String>{ c.name, c.issuer, c.dates }, ' | '));
        }
        return lines.isEmpty() ? null : String.join(lines, '\n');
    }

    public static String projectsText(Profile p) {
        List<String> lines = new List<String>();
        for (Project pr : p.projects) {
            if (pr == null || String.isBlank(pr.name)) continue;
            String line = joinParts(new List<String>{ pr.name, pr.dates, String.isBlank(pr.skills) ? null : 'Skills: ' + pr.skills }, ' | ');
            if (String.isNotBlank(pr.description)) line += '\n    ' + pr.description.replaceAll('\\s+', ' ').trim();
            lines.add(line);
        }
        return lines.isEmpty() ? null : String.join(lines, '\n');
    }

    /**
     * SHA-256 of what matters for scoring, so an unchanged profile is not scored again.
     * Certifications and projects are added only when present, so a profile without them keeps its old hash.
     */
    public static String hashOf(Profile p) {
        List<String> parts = new List<String>{
            nz(p.headline), nz(p.location), nz(experienceText(p)), nz(educationText(p)), nz(skillsText(p)), nz(p.about)
        };
        String certs = certificationsText(p);
        String projs = projectsText(p);
        if (String.isNotBlank(certs) || String.isNotBlank(projs)) {
            parts.add(nz(certs));
            parts.add(nz(projs));
        }
        String basis = String.join(parts, '\n#\n');
        return EncodingUtil.convertToHex(Crypto.generateDigest('SHA-256', Blob.valueOf(basis)));
    }

    /** Writes the profile onto the candidate. Never touches resume fields. */
    public static void applyTo(Account a, Profile p) {
        a.LinkedIn_Headline__c = left(p.headline, 255);
        a.LinkedIn_Location__c = left(p.location, 255);
        a.LinkedIn_About__c = left(p.about, 5000);
        a.LinkedIn_Certifications__c = left(certificationsText(p), 8000);
        a.LinkedIn_Projects__c = left(projectsText(p), 32768);
        a.LinkedIn_Experience__c = left(experienceDisplay(p), 32768);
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
        Decimal years = yearsOfExperience(p);
        if (years != null) {
            person.years = years;
            person.yearsText = years.stripTrailingZeros().toPlainString() + (years == 1 ? ' year' : ' years');
        }
        person.location = p.location;
        for (String s : p.skills) {
            if (String.isBlank(s)) continue;
            String key = JobMatchEngine.norm(s);
            if (String.isBlank(key) || person.skillKeys.contains(key)) continue;
            person.skillKeys.add(key);
            person.skillLabels.add(s.trim());
        }
        // certifications count like the resume's Certification__c records (03-12-2026)
        for (Cert c : p.certifications) {
            if (c != null && String.isNotBlank(c.name)) person.certs.add(c.name.trim().left(200));
        }
        // role descriptions and LinkedIn projects play the part of the resume's project skills and tools
        List<String> proj = new List<String>();
        for (Role r : p.experience) proj.add(joinParts(new List<String>{ r.title, r.description }, ': '));
        for (Project pr : p.projects) {
            if (pr == null || String.isBlank(pr.name)) continue;
            proj.add(joinParts(new List<String>{ pr.name, pr.skills, pr.description }, ': '));
        }
        person.projectSkills = left(joinParts(proj, ', '), 3000);
        person.summary = left(joinParts(new List<String>{ p.headline, p.about }, '. '), 3000);
        person.corpus = ' ' + JobMatchEngine.norm(String.join(person.skillLabels, ' , ') + ' , '
            + String.join(person.certs, ' , ') + ' , '
            + person.projectSkills + ' , ' + nz(person.designation) + ' , ' + person.summary) + ' ';
        return person;
    }

    static final Map<String, Integer> MONTHS = new Map<String, Integer>{
        'jan' => 1, 'feb' => 2, 'mar' => 3, 'apr' => 4, 'may' => 5, 'jun' => 6,
        'jul' => 7, 'aug' => 8, 'sep' => 9, 'oct' => 10, 'nov' => 11, 'dec' => 12
    };

    /**
     * Years actually worked (03-12-2026): each role's start to end month ("May 2022 - Nov 2023" = 19 months,
     * "2019 - Present" = Jan 2019 to this month), overlapping roles counted once, to one decimal.
     * Before, this counted from the earliest start year to today, so a 2022-2023 job showed 4 years.
     */
    public static Decimal yearsOfExperience(Profile p) {
        Pattern range = Pattern.compile('(?i)(?:([a-z]{3})[a-z]*\\s+)?((?:19|20)\\d\\d)\\s*[-\\u2013\\u2014]\\s*(?:(?:([a-z]{3})[a-z]*\\s+)?((?:19|20)\\d\\d)|(present))');
        Date today = Date.today();
        Integer nowIdx = today.year() * 12 + today.month();
        List<List<Integer>> spans = new List<List<Integer>>();
        for (Role r : p.experience) {
            if (r == null || String.isBlank(r.dates)) continue;
            Matcher m = range.matcher(r.dates);
            if (!m.find()) continue;
            Integer sm = monthOf(m.group(1), 1);
            Integer s = Integer.valueOf(m.group(2)) * 12 + sm;
            Integer e = m.group(5) != null ? nowIdx : Integer.valueOf(m.group(4)) * 12 + monthOf(m.group(3), 12);
            e = Math.min(e, nowIdx);
            if (e >= s) spans.add(new List<Integer>{ s, e });
        }
        if (spans.isEmpty()) return null;
        // sort by start (few roles: simple insertion sort), then merge overlaps
        for (Integer i = 1; i < spans.size(); i++) {
            List<Integer> cur = spans[i];
            Integer j = i - 1;
            while (j >= 0 && spans[j][0] > cur[0]) {
                spans[j + 1] = spans[j];
                j--;
            }
            spans[j + 1] = cur;
        }
        Integer months = 0;
        Integer curS = spans[0][0];
        Integer curE = spans[0][1];
        for (Integer i = 1; i < spans.size(); i++) {
            if (spans[i][0] <= curE + 1) {
                curE = Math.max(curE, spans[i][1]);
            } else {
                months += curE - curS + 1;
                curS = spans[i][0];
                curE = spans[i][1];
            }
        }
        months += curE - curS + 1;
        return (months / 12.0).setScale(1, RoundingMode.HALF_UP);
    }

    static Integer monthOf(String abbr, Integer fallback) {
        if (String.isBlank(abbr)) return fallback;
        Integer m = MONTHS.get(abbr.toLowerCase());
        return m == null ? fallback : m;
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
