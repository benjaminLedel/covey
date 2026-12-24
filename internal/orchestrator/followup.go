package orchestrator

// Coming back to something later (covey/follow_up, #956).
const (
	// originFollowUp marks a task an agent put off, as originAgentTask marks
	// one it created for now.
	originFollowUp = "follow_up"

	// maxFollowUps is how often one thing is put off before a person hears of
	// it.
	maxFollowUps = 20
)
