# Inventaris Rute API Malva

> **Dibuat otomatis oleh `go run ./cmd/apidoc` — jangan diedit manual.**
> Sumber kebenaran: `backend/internal/server/server.go` (fungsi `Routes()`).
> Regenerasi: `cd backend && go run ./cmd/apidoc`
> Verifikasi sinkron: `cd backend && go run ./cmd/apidoc -check`

Total endpoint API: **168** (+1 penyajian berkas statis `GET /uploads/`).

## Ringkasan per Tag

| Tag | Jumlah Endpoint |
|---|---:|
| system | 2 |
| auth | 12 |
| me | 2 |
| device-tokens | 2 |
| screenings | 3 |
| screening-reviews | 1 |
| patient-professional-links | 2 |
| professional-notes | 2 |
| follow-ups | 3 |
| mood-checkins | 4 |
| diary-entries | 9 |
| diary-media | 2 |
| medications | 4 |
| medication-logs | 2 |
| timeline | 1 |
| audit-logs | 1 |
| privacy | 2 |
| messages | 3 |
| notifications | 4 |
| realtime | 1 |
| emergency-contacts | 4 |
| crisis-alerts | 1 |
| crisis-incidents | 2 |
| crisis-incident-log | 1 |
| sos-blast-status | 1 |
| credentials | 2 |
| upload | 1 |
| patient-avatar | 2 |
| chat-attachments | 2 |
| uploads | 1 |
| psych-tests | 1 |
| doctors | 6 |
| pricing | 1 |
| bookings | 3 |
| payments | 3 |
| config | 1 |
| webhooks | 1 |
| care-packages | 3 |
| care-sessions | 11 |
| google | 1 |
| professionals | 1 |
| meet | 1 |
| care-refunds | 1 |
| chat-permission | 1 |
| professional | 7 |
| review-entitlements | 2 |
| earnings | 3 |
| e-prescriptions | 6 |
| health-record | 7 |
| goals | 4 |
| habit-logs | 2 |
| therapy-submissions | 6 |
| admin | 18 |

## `system`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/` | root | publik | 220 |
| GET | `/healthz` | health | publik | 221 |

## `auth`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/auth/register` | register | publik | 222 |
| POST | `/v1/auth/login` | login | publik | 223 |
| POST | `/v1/auth/google` | googleLogin | publik | 224 |
| POST | `/v1/auth/link-google` | linkGoogle | bearer | 225 |
| POST | `/v1/auth/bind-google` | bindGoogle | bearer | 226 |
| POST | `/v1/auth/unbind-google` | unbindGoogle | bearer | 227 |
| GET | `/v1/auth/google-identity` | googleIdentityStatus | bearer | 228 |
| POST | `/v1/auth/google-token-exchange` | exchangeGoogleToken | bearer | 229 |
| POST | `/v1/auth/complete-professional` | completeProfessionalProfile | bearer | 230 |
| POST | `/v1/auth/refresh` | refresh | publik | 231 |
| POST | `/v1/auth/logout` | logout | publik | 232 |
| POST | `/v1/auth/change-password` | changePassword | bearer | 233 |

## `me`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/me` | me | bearer | 234 |
| PATCH | `/v1/me` | updateMe | bearer | 235 |

## `device-tokens`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/device-tokens` | upsertDeviceToken | bearer | 236 |
| DELETE | `/v1/device-tokens` | deleteDeviceToken | bearer | 239 |

## `screenings`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/screenings` | createScreening | bearer | 240 |
| GET | `/v1/screenings` | listScreenings | bearer | 241 |
| POST | `/v1/screenings/{screening_id}/review` | reviewScreening | bearer | 242 |

## `screening-reviews`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/screening-reviews` | listScreeningReviews | bearer | 243 |

## `patient-professional-links`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/patient-professional-links` | listPatientProfessionalLinks | bearer | 244 |
| POST | `/v1/patient-professional-links` | linkPatientToProfessional | bearer | 245 |

## `professional-notes`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/professional-notes` | listProfessionalNotes | bearer | 246 |
| POST | `/v1/professional-notes` | createProfessionalNote | bearer | 247 |

## `follow-ups`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/follow-ups` | listFollowUps | bearer | 248 |
| POST | `/v1/follow-ups` | createFollowUp | bearer | 249 |
| PATCH | `/v1/follow-ups/{follow_up_id}/read` | markFollowUpRead | bearer | 250 |

## `mood-checkins`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/mood-checkins` | listMoodCheckins | bearer | 251 |
| POST | `/v1/mood-checkins` | createMoodCheckin | bearer | 252 |
| PATCH | `/v1/mood-checkins/{checkin_id}` | updateMoodCheckin | bearer | 253 |
| DELETE | `/v1/mood-checkins/{checkin_id}` | deleteMoodCheckin | bearer | 254 |

## `diary-entries`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/diary-entries` | listDiaryEntries | bearer | 255 |
| POST | `/v1/diary-entries` | createDiaryEntry | bearer | 258 |
| GET | `/v1/diary-entries/{diary_id}` | getDiaryEntry | bearer | 259 |
| PUT | `/v1/diary-entries/{diary_id}` | updateDiaryEntry | bearer | 260 |
| DELETE | `/v1/diary-entries/{diary_id}` | deleteDiaryEntry | bearer | 261 |
| GET | `/v1/diary-entries/{diary_id}/access` | getDiaryAccess | bearer | 262 |
| PUT | `/v1/diary-entries/{diary_id}/access/{professional_id}` | setDiaryRecipient | bearer | 263 |
| DELETE | `/v1/diary-entries/{diary_id}/access/{professional_id}` | setDiaryRecipient | bearer | 264 |
| PATCH | `/v1/diary-entries/{diary_id}/feedback` | updateDiaryFeedback | bearer | 265 |

## `diary-media`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/diary-media` | uploadDiaryImage | bearer | 256 |
| GET | `/v1/diary-media/{patient_id}/{filename}` | getDiaryImage | bearer | 257 |

## `medications`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/medications` | listMedications | bearer | 266 |
| POST | `/v1/medications` | createMedication | bearer | 267 |
| PUT | `/v1/medications/{medication_id}` | updateMedication | bearer | 271 |
| DELETE | `/v1/medications/{medication_id}` | deleteMedication | bearer | 272 |

## `medication-logs`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/medication-logs` | listMedicationLogs | bearer | 273 |
| POST | `/v1/medication-logs` | createMedicationLog | bearer | 274 |

## `timeline`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/timeline` | timeline | bearer | 275 |

## `audit-logs`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/audit-logs` | auditLogs | bearer | 276 |

## `privacy`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/privacy/consents` | getPrivacyConsent | bearer | 277 |
| PUT | `/v1/privacy/consents` | updatePrivacyConsent | bearer | 278 |

## `messages`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/messages` | listMessages | bearer | 279 |
| POST | `/v1/messages` | sendMessage | bearer | 280 |
| DELETE | `/v1/messages/{message_id}` | deleteChatMessage | bearer | 281 |

## `notifications`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/notifications` | listNotifications | bearer | 282 |
| PATCH | `/v1/notifications/read-all` | markAllNotificationsRead | bearer | 283 |
| PATCH | `/v1/notifications/{notification_id}/read` | markNotificationRead | bearer | 284 |
| POST | `/v1/notifications/test` | testNotification | bearer | 285 |

## `realtime`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/realtime/ws` | realtimeWS | bearer (query token) | 286 |

## `emergency-contacts`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/emergency-contacts` | listEmergencyContacts | bearer | 288 |
| POST | `/v1/emergency-contacts` | createEmergencyContact | bearer | 289 |
| PUT | `/v1/emergency-contacts/{id}` | updateEmergencyContact | bearer | 290 |
| DELETE | `/v1/emergency-contacts/{id}` | deleteEmergencyContact | bearer | 291 |

## `crisis-alerts`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/crisis-alerts` | handleCrisisAlertV2 | bearer | 292 |

## `crisis-incidents`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/crisis-incidents` | listCrisisIncidents | bearer | 293 |
| POST | `/v1/crisis-incidents/{id}/resolve` | resolveCrisisIncident | bearer | 294 |

## `crisis-incident-log`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/crisis-incident-log` | listCrisisIncidentLog | bearer | 295 |

## `sos-blast-status`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/sos-blast-status` | listBlastStatus | bearer | 296 |

## `credentials`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/credentials` | uploadCredentials | bearer | 298 |
| GET | `/v1/credentials/me` | getMyCredentials | bearer | 299 |

## `upload`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/upload` | uploadFile | bearer | 301 |

## `patient-avatar`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/patient-avatar` | getPatientAvatar | bearer | 302 |
| PUT | `/v1/patient-avatar` | putPatientAvatar | bearer | 303 |

## `chat-attachments`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/chat-attachments` | uploadChatAttachment | bearer | 304 |
| GET | `/v1/chat-attachments/{attachment_id}` | getChatAttachment | bearer | 305 |

## `uploads`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/uploads/` | uploads (statis) | publik | 308 |

## `psych-tests`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/psych-tests` | listPsychTests | publik | 310 |

## `doctors`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/doctors/search` | searchDoctors | publik | 313 |
| GET | `/v1/doctors/{user_id}` | getDoctorProfile | publik | 314 |
| GET | `/v1/doctors/{user_id}/slots` | getDoctorAvailableSlots | publik | 315 |
| GET | `/v1/doctors/{user_id}/availability` | getDoctorAvailability | publik | 316 |
| GET | `/v1/doctors/{user_id}/reviews` | listDoctorReviews | publik | 368 |
| POST | `/v1/doctors/{user_id}/reviews` | createDoctorReview | bearer | 369 |

## `pricing`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/pricing` | getPricing | bearer | 317 |

## `bookings`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/bookings` | createBooking | bearer | 319 |
| POST | `/v1/bookings/{booking_id}/cancel` | cancelPendingBooking | bearer | 320 |
| GET | `/v1/bookings` | listBookings | bearer | 329 |

## `payments`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/payments` | createPayment | bearer | 321 |
| POST | `/v1/payments/mark-paid` | markPaymentPaid | bearer | 322 |
| GET | `/v1/payments/{reference}` | getPaymentStatus | bearer | 324 |

## `config`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/config/payment` | paymentConfigHandler | publik | 326 |

## `webhooks`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/webhooks/payment` | paymentWebhook | signature | 328 |

## `care-packages`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/care-packages` | createCarePackage | bearer | 331 |
| GET | `/v1/care-packages` | listCarePackages | bearer | 332 |
| POST | `/v1/care-packages/{package_id}/cancel` | cancelPendingCarePackage | bearer | 333 |

## `care-sessions`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/care-sessions` | scheduleSession | bearer | 334 |
| GET | `/v1/care-sessions` | listCareSessions | bearer | 335 |
| GET | `/v1/care-sessions/{session_id}/note-context` | careSessionNoteContext | bearer | 336 |
| PATCH | `/v1/care-sessions/{session_id}` | updateCareSession | bearer | 337 |
| POST | `/v1/care-sessions/{session_id}/reschedule` | rescheduleCareSession | bearer | 338 |
| GET | `/v1/care-sessions/{session_id}/reschedule-slots` | careRescheduleSlots | bearer | 339 |
| POST | `/v1/care-sessions/{session_id}/reschedule-offers` | createCareRescheduleOffer | bearer | 340 |
| PATCH | `/v1/care-sessions/{session_id}/reschedule-offers/{offer_id}` | resolveCareRescheduleOffer | bearer | 341 |
| POST | `/v1/care-sessions/{session_id}/meet-link` | ensureMeetLinkHandler | bearer | 343 |
| PUT | `/v1/care-sessions/{session_id}/meet-link` | setManualMeetLinkHandler | bearer | 346 |
| POST | `/v1/care-sessions/{session_id}/refund` | refundCareSession | bearer | 356 |

## `google`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/google/status` | googleStatusHandler | bearer | 348 |

## `professionals`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/professionals/{professional_id}/meet-status` | meetStatusHandler | bearer | 352 |

## `meet`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/meet/quick` | createQuickMeet | bearer | 354 |

## `care-refunds`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/care-refunds` | listCareRefunds | bearer | 357 |

## `chat-permission`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/chat-permission` | chatPermission | bearer | 358 |

## `professional`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/professional/time-off` | listTimeOff | bearer | 360 |
| POST | `/v1/professional/time-off` | addTimeOff | bearer | 361 |
| DELETE | `/v1/professional/time-off/{id}` | deleteTimeOff | bearer | 362 |
| PUT | `/v1/professional/pricing` | updatePricing | bearer | 363 |
| GET | `/v1/professional/schedules` | listMySchedules | bearer | 364 |
| PUT | `/v1/professional/schedules` | updateMySchedules | bearer | 365 |
| DELETE | `/v1/professional/schedules/{id}` | deleteMySchedule | bearer | 367 |

## `review-entitlements`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/review-entitlements` | listReviewEntitlements | bearer | 370 |
| POST | `/v1/review-entitlements/prompt` | claimReviewPrompt | bearer | 371 |

## `earnings`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/earnings` | earningsSummary | bearer | 372 |
| POST | `/v1/earnings/payout` | requestPayoutAll | bearer | 374 |
| POST | `/v1/earnings/{earning_id}/payout` | requestPayout | bearer | 375 |

## `e-prescriptions`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/e-prescriptions` | createEPrescription | bearer | 376 |
| GET | `/v1/e-prescriptions` | listEPrescriptions | bearer | 377 |
| GET | `/v1/e-prescriptions/{id}` | getEPrescription | bearer | 378 |
| PUT | `/v1/e-prescriptions/{id}` | updateEPrescription | bearer | 379 |
| DELETE | `/v1/e-prescriptions/{id}` | deleteEPrescription | bearer | 380 |
| GET | `/v1/e-prescriptions/verify` | verifyEPrescriptionQR | publik | 382 |

## `health-record`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/health-record` | getHealthRecord | bearer | 384 |
| PUT | `/v1/health-record` | updateHealthRecord | bearer | 385 |
| GET | `/v1/health-record/access` | getHealthRecordAccess | bearer | 386 |
| GET | `/v1/health-record/allergies` | listHealthRecordAllergies | bearer | 387 |
| POST | `/v1/health-record/allergies` | createHealthRecordAllergy | bearer | 388 |
| PUT | `/v1/health-record/allergies/{allergy_id}` | updateHealthRecordAllergy | bearer | 389 |
| DELETE | `/v1/health-record/allergies/{allergy_id}` | deleteHealthRecordAllergy | bearer | 390 |

## `goals`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/goals` | listGoals | bearer | 392 |
| POST | `/v1/goals` | createGoal | bearer | 393 |
| PATCH | `/v1/goals/{goal_id}` | updateGoal | bearer | 394 |
| DELETE | `/v1/goals/{goal_id}` | deleteGoal | bearer | 395 |

## `habit-logs`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/habit-logs` | listHabitLogs | bearer | 396 |
| POST | `/v1/habit-logs` | logHabit | bearer | 397 |

## `therapy-submissions`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/therapy-submissions` | listTherapySubmissions | bearer | 399 |
| POST | `/v1/therapy-submissions` | createTherapySubmission | bearer | 400 |
| GET | `/v1/therapy-submissions/{submission_id}` | getTherapySubmission | bearer | 401 |
| PUT | `/v1/therapy-submissions/{submission_id}` | updateTherapySubmission | bearer | 402 |
| POST | `/v1/therapy-submissions/{submission_id}/share` | shareTherapySubmission | bearer | 403 |
| DELETE | `/v1/therapy-submissions/{submission_id}` | deleteTherapySubmission | bearer | 404 |

## `admin`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/admin/users` | listAdminUsers | bearer (admin) | 406 |
| PATCH | `/v1/admin/users/{user_id}` | updateAdminUser | bearer (admin) | 407 |
| DELETE | `/v1/admin/users/{user_id}` | deleteAdminUser | bearer (admin) | 408 |
| GET | `/v1/admin/credentials/pending` | listPendingCredentials | bearer (admin) | 409 |
| POST | `/v1/admin/credentials/{id}/verify` | verifyCredential | bearer (admin) | 410 |
| POST | `/v1/admin/doctors` | createAdminDoctor | bearer (admin) | 411 |
| GET | `/v1/admin/doctors` | listAdminDoctors | bearer (admin) | 412 |
| GET | `/v1/admin/doctors/{user_id}` | getAdminDoctor | bearer (admin) | 413 |
| PUT | `/v1/admin/doctors/{user_id}` | updateAdminDoctor | bearer (admin) | 414 |
| GET | `/v1/admin/overview` | adminOverview | bearer (admin) | 419 |
| GET | `/v1/admin/payments` | listAdminPayments | bearer (admin) | 420 |
| GET | `/v1/admin/payments/{payment_id}` | getAdminPayment | bearer (admin) | 421 |
| POST | `/v1/admin/payments/{payment_id}/override` | overrideAdminPayment | bearer (admin) | 422 |
| GET | `/v1/admin/pricing` | listAdminPricing | bearer (admin) | 423 |
| PUT | `/v1/admin/pricing/{professional_id}` | updateAdminPricing | bearer (admin) | 424 |
| GET | `/v1/admin/refunds` | listAdminRefunds | bearer (admin) | 425 |
| POST | `/v1/admin/users/{user_id}/reset-password` | resetAdminUserPassword | bearer (admin) | 426 |
| POST | `/v1/admin/users/{user_id}/revoke-sessions` | revokeAdminUserSessions | bearer (admin) | 427 |

