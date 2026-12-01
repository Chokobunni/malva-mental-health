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
| GET | `/` | root | publik | 216 |
| GET | `/healthz` | health | publik | 217 |

## `auth`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/auth/register` | register | publik | 218 |
| POST | `/v1/auth/login` | login | publik | 219 |
| POST | `/v1/auth/google` | googleLogin | publik | 220 |
| POST | `/v1/auth/link-google` | linkGoogle | bearer | 221 |
| POST | `/v1/auth/bind-google` | bindGoogle | bearer | 222 |
| POST | `/v1/auth/unbind-google` | unbindGoogle | bearer | 223 |
| GET | `/v1/auth/google-identity` | googleIdentityStatus | bearer | 224 |
| POST | `/v1/auth/google-token-exchange` | exchangeGoogleToken | bearer | 225 |
| POST | `/v1/auth/complete-professional` | completeProfessionalProfile | bearer | 226 |
| POST | `/v1/auth/refresh` | refresh | publik | 227 |
| POST | `/v1/auth/logout` | logout | publik | 228 |
| POST | `/v1/auth/change-password` | changePassword | bearer | 229 |

## `me`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/me` | me | bearer | 230 |
| PATCH | `/v1/me` | updateMe | bearer | 231 |

## `device-tokens`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/device-tokens` | upsertDeviceToken | bearer | 232 |
| DELETE | `/v1/device-tokens` | deleteDeviceToken | bearer | 235 |

## `screenings`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/screenings` | createScreening | bearer | 236 |
| GET | `/v1/screenings` | listScreenings | bearer | 237 |
| POST | `/v1/screenings/{screening_id}/review` | reviewScreening | bearer | 238 |

## `screening-reviews`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/screening-reviews` | listScreeningReviews | bearer | 239 |

## `patient-professional-links`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/patient-professional-links` | listPatientProfessionalLinks | bearer | 240 |
| POST | `/v1/patient-professional-links` | linkPatientToProfessional | bearer | 241 |

## `professional-notes`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/professional-notes` | listProfessionalNotes | bearer | 242 |
| POST | `/v1/professional-notes` | createProfessionalNote | bearer | 243 |

## `follow-ups`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/follow-ups` | listFollowUps | bearer | 244 |
| POST | `/v1/follow-ups` | createFollowUp | bearer | 245 |
| PATCH | `/v1/follow-ups/{follow_up_id}/read` | markFollowUpRead | bearer | 246 |

## `mood-checkins`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/mood-checkins` | listMoodCheckins | bearer | 247 |
| POST | `/v1/mood-checkins` | createMoodCheckin | bearer | 248 |
| PATCH | `/v1/mood-checkins/{checkin_id}` | updateMoodCheckin | bearer | 249 |
| DELETE | `/v1/mood-checkins/{checkin_id}` | deleteMoodCheckin | bearer | 250 |

## `diary-entries`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/diary-entries` | listDiaryEntries | bearer | 251 |
| POST | `/v1/diary-entries` | createDiaryEntry | bearer | 254 |
| GET | `/v1/diary-entries/{diary_id}` | getDiaryEntry | bearer | 255 |
| PUT | `/v1/diary-entries/{diary_id}` | updateDiaryEntry | bearer | 256 |
| DELETE | `/v1/diary-entries/{diary_id}` | deleteDiaryEntry | bearer | 257 |
| GET | `/v1/diary-entries/{diary_id}/access` | getDiaryAccess | bearer | 258 |
| PUT | `/v1/diary-entries/{diary_id}/access/{professional_id}` | setDiaryRecipient | bearer | 259 |
| DELETE | `/v1/diary-entries/{diary_id}/access/{professional_id}` | setDiaryRecipient | bearer | 260 |
| PATCH | `/v1/diary-entries/{diary_id}/feedback` | updateDiaryFeedback | bearer | 261 |

## `diary-media`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/diary-media` | uploadDiaryImage | bearer | 252 |
| GET | `/v1/diary-media/{patient_id}/{filename}` | getDiaryImage | bearer | 253 |

## `medications`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/medications` | listMedications | bearer | 262 |
| POST | `/v1/medications` | createMedication | bearer | 263 |
| PUT | `/v1/medications/{medication_id}` | updateMedication | bearer | 267 |
| DELETE | `/v1/medications/{medication_id}` | deleteMedication | bearer | 268 |

## `medication-logs`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/medication-logs` | listMedicationLogs | bearer | 269 |
| POST | `/v1/medication-logs` | createMedicationLog | bearer | 270 |

## `timeline`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/timeline` | timeline | bearer | 271 |

## `audit-logs`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/audit-logs` | auditLogs | bearer | 272 |

## `privacy`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/privacy/consents` | getPrivacyConsent | bearer | 273 |
| PUT | `/v1/privacy/consents` | updatePrivacyConsent | bearer | 274 |

## `messages`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/messages` | listMessages | bearer | 275 |
| POST | `/v1/messages` | sendMessage | bearer | 276 |
| DELETE | `/v1/messages/{message_id}` | deleteChatMessage | bearer | 277 |

## `notifications`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/notifications` | listNotifications | bearer | 278 |
| PATCH | `/v1/notifications/read-all` | markAllNotificationsRead | bearer | 279 |
| PATCH | `/v1/notifications/{notification_id}/read` | markNotificationRead | bearer | 280 |
| POST | `/v1/notifications/test` | testNotification | bearer | 281 |

## `realtime`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/realtime/ws` | realtimeWS | bearer (query token) | 282 |

## `emergency-contacts`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/emergency-contacts` | listEmergencyContacts | bearer | 284 |
| POST | `/v1/emergency-contacts` | createEmergencyContact | bearer | 285 |
| PUT | `/v1/emergency-contacts/{id}` | updateEmergencyContact | bearer | 286 |
| DELETE | `/v1/emergency-contacts/{id}` | deleteEmergencyContact | bearer | 287 |

## `crisis-alerts`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/crisis-alerts` | handleCrisisAlertV2 | bearer | 288 |

## `crisis-incidents`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/crisis-incidents` | listCrisisIncidents | bearer | 289 |
| POST | `/v1/crisis-incidents/{id}/resolve` | resolveCrisisIncident | bearer | 290 |

## `crisis-incident-log`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/crisis-incident-log` | listCrisisIncidentLog | bearer | 291 |

## `sos-blast-status`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/sos-blast-status` | listBlastStatus | bearer | 292 |

## `credentials`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/credentials` | uploadCredentials | bearer | 294 |
| GET | `/v1/credentials/me` | getMyCredentials | bearer | 295 |

## `upload`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/upload` | uploadFile | bearer | 297 |

## `patient-avatar`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/patient-avatar` | getPatientAvatar | bearer | 298 |
| PUT | `/v1/patient-avatar` | putPatientAvatar | bearer | 299 |

## `chat-attachments`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/chat-attachments` | uploadChatAttachment | bearer | 300 |
| GET | `/v1/chat-attachments/{attachment_id}` | getChatAttachment | bearer | 301 |

## `uploads`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/uploads/` | uploads (statis) | publik | 304 |

## `psych-tests`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/psych-tests` | listPsychTests | publik | 306 |

## `doctors`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/doctors/search` | searchDoctors | publik | 309 |
| GET | `/v1/doctors/{user_id}` | getDoctorProfile | publik | 310 |
| GET | `/v1/doctors/{user_id}/slots` | getDoctorAvailableSlots | publik | 311 |
| GET | `/v1/doctors/{user_id}/availability` | getDoctorAvailability | publik | 312 |
| GET | `/v1/doctors/{user_id}/reviews` | listDoctorReviews | publik | 364 |
| POST | `/v1/doctors/{user_id}/reviews` | createDoctorReview | bearer | 365 |

## `pricing`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/pricing` | getPricing | bearer | 313 |

## `bookings`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/bookings` | createBooking | bearer | 315 |
| POST | `/v1/bookings/{booking_id}/cancel` | cancelPendingBooking | bearer | 316 |
| GET | `/v1/bookings` | listBookings | bearer | 325 |

## `payments`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/payments` | createPayment | bearer | 317 |
| POST | `/v1/payments/mark-paid` | markPaymentPaid | bearer | 318 |
| GET | `/v1/payments/{reference}` | getPaymentStatus | bearer | 320 |

## `config`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/config/payment` | paymentConfigHandler | publik | 322 |

## `webhooks`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/webhooks/payment` | paymentWebhook | signature | 324 |

## `care-packages`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/care-packages` | createCarePackage | bearer | 327 |
| GET | `/v1/care-packages` | listCarePackages | bearer | 328 |
| POST | `/v1/care-packages/{package_id}/cancel` | cancelPendingCarePackage | bearer | 329 |

## `care-sessions`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/care-sessions` | scheduleSession | bearer | 330 |
| GET | `/v1/care-sessions` | listCareSessions | bearer | 331 |
| GET | `/v1/care-sessions/{session_id}/note-context` | careSessionNoteContext | bearer | 332 |
| PATCH | `/v1/care-sessions/{session_id}` | updateCareSession | bearer | 333 |
| POST | `/v1/care-sessions/{session_id}/reschedule` | rescheduleCareSession | bearer | 334 |
| GET | `/v1/care-sessions/{session_id}/reschedule-slots` | careRescheduleSlots | bearer | 335 |
| POST | `/v1/care-sessions/{session_id}/reschedule-offers` | createCareRescheduleOffer | bearer | 336 |
| PATCH | `/v1/care-sessions/{session_id}/reschedule-offers/{offer_id}` | resolveCareRescheduleOffer | bearer | 337 |
| POST | `/v1/care-sessions/{session_id}/meet-link` | ensureMeetLinkHandler | bearer | 339 |
| PUT | `/v1/care-sessions/{session_id}/meet-link` | setManualMeetLinkHandler | bearer | 342 |
| POST | `/v1/care-sessions/{session_id}/refund` | refundCareSession | bearer | 352 |

## `google`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/google/status` | googleStatusHandler | bearer | 344 |

## `professionals`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/professionals/{professional_id}/meet-status` | meetStatusHandler | bearer | 348 |

## `meet`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/meet/quick` | createQuickMeet | bearer | 350 |

## `care-refunds`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/care-refunds` | listCareRefunds | bearer | 353 |

## `chat-permission`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/chat-permission` | chatPermission | bearer | 354 |

## `professional`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/professional/time-off` | listTimeOff | bearer | 356 |
| POST | `/v1/professional/time-off` | addTimeOff | bearer | 357 |
| DELETE | `/v1/professional/time-off/{id}` | deleteTimeOff | bearer | 358 |
| PUT | `/v1/professional/pricing` | updatePricing | bearer | 359 |
| GET | `/v1/professional/schedules` | listMySchedules | bearer | 360 |
| PUT | `/v1/professional/schedules` | updateMySchedules | bearer | 361 |
| DELETE | `/v1/professional/schedules/{id}` | deleteMySchedule | bearer | 363 |

## `review-entitlements`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/review-entitlements` | listReviewEntitlements | bearer | 366 |
| POST | `/v1/review-entitlements/prompt` | claimReviewPrompt | bearer | 367 |

## `earnings`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/earnings` | earningsSummary | bearer | 368 |
| POST | `/v1/earnings/payout` | requestPayoutAll | bearer | 370 |
| POST | `/v1/earnings/{earning_id}/payout` | requestPayout | bearer | 371 |

## `e-prescriptions`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/e-prescriptions` | createEPrescription | bearer | 372 |
| GET | `/v1/e-prescriptions` | listEPrescriptions | bearer | 373 |
| GET | `/v1/e-prescriptions/{id}` | getEPrescription | bearer | 374 |
| PUT | `/v1/e-prescriptions/{id}` | updateEPrescription | bearer | 375 |
| DELETE | `/v1/e-prescriptions/{id}` | deleteEPrescription | bearer | 376 |
| GET | `/v1/e-prescriptions/verify` | verifyEPrescriptionQR | publik | 378 |

## `health-record`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/health-record` | getHealthRecord | bearer | 380 |
| PUT | `/v1/health-record` | updateHealthRecord | bearer | 381 |
| GET | `/v1/health-record/access` | getHealthRecordAccess | bearer | 382 |
| GET | `/v1/health-record/allergies` | listHealthRecordAllergies | bearer | 383 |
| POST | `/v1/health-record/allergies` | createHealthRecordAllergy | bearer | 384 |
| PUT | `/v1/health-record/allergies/{allergy_id}` | updateHealthRecordAllergy | bearer | 385 |
| DELETE | `/v1/health-record/allergies/{allergy_id}` | deleteHealthRecordAllergy | bearer | 386 |

## `goals`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/goals` | listGoals | bearer | 388 |
| POST | `/v1/goals` | createGoal | bearer | 389 |
| PATCH | `/v1/goals/{goal_id}` | updateGoal | bearer | 390 |
| DELETE | `/v1/goals/{goal_id}` | deleteGoal | bearer | 391 |

## `habit-logs`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/habit-logs` | listHabitLogs | bearer | 392 |
| POST | `/v1/habit-logs` | logHabit | bearer | 393 |

## `therapy-submissions`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/therapy-submissions` | listTherapySubmissions | bearer | 395 |
| POST | `/v1/therapy-submissions` | createTherapySubmission | bearer | 396 |
| GET | `/v1/therapy-submissions/{submission_id}` | getTherapySubmission | bearer | 397 |
| PUT | `/v1/therapy-submissions/{submission_id}` | updateTherapySubmission | bearer | 398 |
| POST | `/v1/therapy-submissions/{submission_id}/share` | shareTherapySubmission | bearer | 399 |
| DELETE | `/v1/therapy-submissions/{submission_id}` | deleteTherapySubmission | bearer | 400 |

## `admin`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/admin/users` | listAdminUsers | bearer (admin) | 402 |
| PATCH | `/v1/admin/users/{user_id}` | updateAdminUser | bearer (admin) | 403 |
| DELETE | `/v1/admin/users/{user_id}` | deleteAdminUser | bearer (admin) | 404 |
| GET | `/v1/admin/credentials/pending` | listPendingCredentials | bearer (admin) | 405 |
| POST | `/v1/admin/credentials/{id}/verify` | verifyCredential | bearer (admin) | 406 |
| POST | `/v1/admin/doctors` | createAdminDoctor | bearer (admin) | 407 |
| GET | `/v1/admin/doctors` | listAdminDoctors | bearer (admin) | 408 |
| GET | `/v1/admin/doctors/{user_id}` | getAdminDoctor | bearer (admin) | 409 |
| PUT | `/v1/admin/doctors/{user_id}` | updateAdminDoctor | bearer (admin) | 410 |
| GET | `/v1/admin/overview` | adminOverview | bearer (admin) | 415 |
| GET | `/v1/admin/payments` | listAdminPayments | bearer (admin) | 416 |
| GET | `/v1/admin/payments/{payment_id}` | getAdminPayment | bearer (admin) | 417 |
| POST | `/v1/admin/payments/{payment_id}/override` | overrideAdminPayment | bearer (admin) | 418 |
| GET | `/v1/admin/pricing` | listAdminPricing | bearer (admin) | 419 |
| PUT | `/v1/admin/pricing/{professional_id}` | updateAdminPricing | bearer (admin) | 420 |
| GET | `/v1/admin/refunds` | listAdminRefunds | bearer (admin) | 421 |
| POST | `/v1/admin/users/{user_id}/reset-password` | resetAdminUserPassword | bearer (admin) | 422 |
| POST | `/v1/admin/users/{user_id}/revoke-sessions` | revokeAdminUserSessions | bearer (admin) | 423 |

