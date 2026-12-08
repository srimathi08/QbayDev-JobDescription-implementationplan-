/**
 * Cryptographic token lifecycle service for iBRAVE Connect Candidate Reply Portal.
 * Generates 256-bit URL-safe random tokens and stores ONLY SHA-256 hashes in Salesforce.
 * Supports expiry, revocation, rotation, and closed-conversation enforcement.
 */
public with sharing class ConnectTokenService {

    public class GeneratedToken {
        public String rawToken;
        public String tokenHash;
        public Datetime expiresAt;
    }

    /** Generates a 256-bit cryptographically random URL-safe token and its SHA-256 hex digest. */
    public static GeneratedToken generateToken(Integer expiryHours) {
        Blob key = Crypto.generateAesKey(256);
        String b64 = EncodingUtil.base64Encode(key);
        String urlSafe = b64.replace('+', '-').replace('/', '_').replace('=', '');
        Integer hours = (expiryHours != null && expiryHours > 0) ? expiryHours : 168;

        GeneratedToken gt = new GeneratedToken();
        gt.rawToken = urlSafe;
        gt.tokenHash = hashToken(urlSafe);
        gt.expiresAt = Datetime.now().addHours(hours);
        return gt;
    }

    /** Computes deterministic SHA-256 lowercase hex digest (64 chars) for storage and lookup. */
    public static String hashToken(String rawToken) {
        if (String.isBlank(rawToken)) {
            return null;
        }
        Blob digest = Crypto.generateDigest('SHA-256', Blob.valueOf(rawToken.trim()));
        return EncodingUtil.convertToHex(digest);
    }

    /** Builds the external CandidatePortal reply URL for an outbound email. */
    public static String buildPortalReplyUrl(String portalBaseUrl, String rawToken) {
        if (String.isBlank(portalBaseUrl) || String.isBlank(rawToken)) {
            return null;
        }
        return portalBaseUrl.trim().removeEnd('/') + '/CandidateReplyPage?token=' + EncodingUtil.urlEncode(rawToken, 'UTF-8');
    }

    /**
     * Validates a conversation record fetched by Reply_Token_Hash__c.
     * Returns null when valid, or a generic user-facing error when invalid/expired/revoked/closed.
     */
    public static String validateRootRecord(Candidate_Communication__c root) {
        if (root == null) {
            return 'This reply link is invalid or no longer available.';
        }
        if (root.Reply_Token_Revoked__c == true) {
            return 'This reply link has been revoked and is no longer active.';
        }
        if (root.Conversation_Status__c == 'Closed') {
            return 'This conversation has been closed by the recruiting team.';
        }
        if (root.Reply_Token_Expires_At__c == null || root.Reply_Token_Expires_At__c <= Datetime.now()) {
            return 'This reply link has expired. Please contact your recruiter for an updated link.';
        }
        return null;
    }

    /** Revokes any active token on all outbound nodes sharing a Conversation_Ref__c. */
    public static void revokeConversationTokens(Id accountId, String conversationRef) {
        if (accountId == null || String.isBlank(conversationRef)) {
            return;
        }
        List<Candidate_Communication__c> toUpdate = new List<Candidate_Communication__c>();
        for (Candidate_Communication__c row : [
            SELECT Id, Parent_Communication__c
            FROM Candidate_Communication__c
            WHERE Candidate_Account__c = :accountId
              AND Conversation_Ref__c = :conversationRef
              AND Direction__c = 'Outbound'
            WITH USER_MODE
        ]) {
            Candidate_Communication__c upd = new Candidate_Communication__c(
                Id = row.Id,
                Reply_Token_Revoked__c = true
            );
            if (row.Parent_Communication__c == null) {
                upd.Conversation_Status__c = 'Closed';
            }
            toUpdate.add(upd);
        }
        if (!toUpdate.isEmpty()) {
            Database.update(toUpdate, AccessLevel.USER_MODE);
        }
    }
}