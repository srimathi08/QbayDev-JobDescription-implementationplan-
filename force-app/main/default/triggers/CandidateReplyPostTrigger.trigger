trigger CandidateReplyPostTrigger on Candidate_Reply_Post__e (after insert) {
    CandidateReplyChatterPoster.post(Trigger.new);
}