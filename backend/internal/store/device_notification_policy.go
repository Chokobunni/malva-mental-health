package store

// DevicePushAllowed is shared by creation and dispatch so old queued work
// cannot bypass the current recipient policy.
func DevicePushAllowed(role, kind string) bool {
	switch kind {
	case "chat_message", "session_reminder", "session_rescheduled",
		"session_scheduled", "session_reminder_day_before":
		return role == "patient" || role == "professional"
	case "session_summary", "session_cancelled_professional", "medication_added",
		"prescription_created", "health_record_updated", "package_activated",
		"payment_confirmed", "payment_deadline", "session_reschedule_offer",
		"package_expiring", "session_review_available", "package_review_available":
		return role == "patient"
	case "session_reschedule_offer_updated", "session_cancelled_patient",
		"session_reschedule_offer_cancelled", "session_rescheduled_by_patient",
		"session_earning_credited", "patient_consultation_message":
		return role == "professional"
	default:
		return false
	}
}
