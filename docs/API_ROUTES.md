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
| GET | `/` | root | publik | 211 |
| GET | `/healthz` | health | publik | 212 |

## `auth`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/auth/register` | register | publik | 213 |
| POST | `/v1/auth/login` | login | publik | 214 |
| POST | `/v1/auth/google` | googleLogin | publik | 215 |
| POST | `/v1/auth/link-google` | linkGoogle | bearer | 216 |
| POST | `/v1/auth/bind-google` | bindGoogle | bearer | 217 |
| POST | `/v1/auth/unbind-google` | unbindGoogle | bearer | 218 |
| GET | `/v1/auth/google-identity` | googleIdentityStatus | bearer | 219 |
| POST | `/v1/auth/google-token-exchange` | exchangeGoogleToken | bearer | 220 |
| POST | `/v1/auth/complete-professional` | completeProfessionalProfile | bearer | 221 |
| POST | `/v1/auth/refresh` | refresh | publik | 222 |
| POST | `/v1/auth/logout` | logout | publik | 223 |
| POST | `/v1/auth/change-password` | changePassword | bearer | 224 |

## `me`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/me` | me | bearer | 225 |
| PATCH | `/v1/me` | updateMe | bearer | 226 |

## `device-tokens`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/device-tokens` | upsertDeviceToken | bearer | 227 |
| DELETE | `/v1/device-tokens` | deleteDeviceToken | bearer | 230 |

## `screenings`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/screenings` | createScreening | bearer | 231 |
| GET | `/v1/screenings` | listScreenings | bearer | 232 |
| POST | `/v1/screenings/{screening_id}/review` | reviewScreening | bearer | 233 |

## `screening-reviews`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/screening-reviews` | listScreeningReviews | bearer | 234 |

## `patient-professional-links`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/patient-professional-links` | listPatientProfessionalLinks | bearer | 235 |
| POST | `/v1/patient-professional-links` | linkPatientToProfessional | bearer | 236 |

## `professional-notes`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/professional-notes` | listProfessionalNotes | bearer | 237 |
| POST | `/v1/professional-notes` | createProfessionalNote | bearer | 238 |

## `follow-ups`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/follow-ups` | listFollowUps | bearer | 239 |
| POST | `/v1/follow-ups` | createFollowUp | bearer | 240 |
| PATCH | `/v1/follow-ups/{follow_up_id}/read` | markFollowUpRead | bearer | 241 |

## `mood-checkins`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/mood-checkins` | listMoodCheckins | bearer | 242 |
| POST | `/v1/mood-checkins` | createMoodCheckin | bearer | 243 |
| PATCH | `/v1/mood-checkins/{checkin_id}` | updateMoodCheckin | bearer | 244 |
| DELETE | `/v1/mood-checkins/{checkin_id}` | deleteMoodCheckin | bearer | 245 |

## `diary-entries`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/diary-entries` | listDiaryEntries | bearer | 246 |
| POST | `/v1/diary-entries` | createDiaryEntry | bearer | 249 |
| GET | `/v1/diary-entries/{diary_id}` | getDiaryEntry | bearer | 250 |
| PUT | `/v1/diary-entries/{diary_id}` | updateDiaryEntry | bearer | 251 |
| DELETE | `/v1/diary-entries/{diary_id}` | deleteDiaryEntry | bearer | 252 |
| GET | `/v1/diary-entries/{diary_id}/access` | getDiaryAccess | bearer | 253 |
| PUT | `/v1/diary-entries/{diary_id}/access/{professional_id}` | setDiaryRecipient | bearer | 254 |
| DELETE | `/v1/diary-entries/{diary_id}/access/{professional_id}` | setDiaryRecipient | bearer | 255 |
| PATCH | `/v1/diary-entries/{diary_id}/feedback` | updateDiaryFeedback | bearer | 256 |

## `diary-media`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/diary-media` | uploadDiaryImage | bearer | 247 |
| GET | `/v1/diary-media/{patient_id}/{filename}` | getDiaryImage | bearer | 248 |

## `medications`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/medications` | listMedications | bearer | 257 |
| POST | `/v1/medications` | createMedication | bearer | 258 |
| PUT | `/v1/medications/{medication_id}` | updateMedication | bearer | 262 |
| DELETE | `/v1/medications/{medication_id}` | deleteMedication | bearer | 263 |

## `medication-logs`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/medication-logs` | listMedicationLogs | bearer | 264 |
| POST | `/v1/medication-logs` | createMedicationLog | bearer | 265 |

## `timeline`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/timeline` | timeline | bearer | 266 |

## `audit-logs`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/audit-logs` | auditLogs | bearer | 267 |

## `privacy`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/privacy/consents` | getPrivacyConsent | bearer | 268 |
| PUT | `/v1/privacy/consents` | updatePrivacyConsent | bearer | 269 |

## `messages`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/messages` | listMessages | bearer | 270 |
| POST | `/v1/messages` | sendMessage | bearer | 271 |
| DELETE | `/v1/messages/{message_id}` | deleteChatMessage | bearer | 272 |

## `notifications`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/notifications` | listNotifications | bearer | 273 |
| PATCH | `/v1/notifications/read-all` | markAllNotificationsRead | bearer | 274 |
| PATCH | `/v1/notifications/{notification_id}/read` | markNotificationRead | bearer | 275 |
| POST | `/v1/notifications/test` | testNotification | bearer | 276 |

## `realtime`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/realtime/ws` | realtimeWS | bearer (query token) | 277 |

## `emergency-contacts`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/emergency-contacts` | listEmergencyContacts | bearer | 279 |
| POST | `/v1/emergency-contacts` | createEmergencyContact | bearer | 280 |
| PUT | `/v1/emergency-contacts/{id}` | updateEmergencyContact | bearer | 281 |
| DELETE | `/v1/emergency-contacts/{id}` | deleteEmergencyContact | bearer | 282 |

## `crisis-alerts`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/crisis-alerts` | handleCrisisAlertV2 | bearer | 283 |

## `crisis-incidents`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/crisis-incidents` | listCrisisIncidents | bearer | 284 |
| POST | `/v1/crisis-incidents/{id}/resolve` | resolveCrisisIncident | bearer | 285 |

## `crisis-incident-log`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/crisis-incident-log` | listCrisisIncidentLog | bearer | 286 |

## `sos-blast-status`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/sos-blast-status` | listBlastStatus | bearer | 287 |

## `credentials`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/credentials` | uploadCredentials | bearer | 289 |
| GET | `/v1/credentials/me` | getMyCredentials | bearer | 290 |

## `upload`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/upload` | uploadFile | bearer | 292 |

## `patient-avatar`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/patient-avatar` | getPatientAvatar | bearer | 293 |
| PUT | `/v1/patient-avatar` | putPatientAvatar | bearer | 294 |

## `chat-attachments`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/chat-attachments` | uploadChatAttachment | bearer | 295 |
| GET | `/v1/chat-attachments/{attachment_id}` | getChatAttachment | bearer | 296 |

## `uploads`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/uploads/` | uploads (statis) | publik | 299 |

## `psych-tests`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/psych-tests` | listPsychTests | publik | 301 |

## `doctors`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/doctors/search` | searchDoctors | publik | 304 |
| GET | `/v1/doctors/{user_id}` | getDoctorProfile | publik | 305 |
| GET | `/v1/doctors/{user_id}/slots` | getDoctorAvailableSlots | publik | 306 |
| GET | `/v1/doctors/{user_id}/availability` | getDoctorAvailability | publik | 307 |
| GET | `/v1/doctors/{user_id}/reviews` | listDoctorReviews | publik | 359 |
| POST | `/v1/doctors/{user_id}/reviews` | createDoctorReview | bearer | 360 |

## `pricing`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/pricing` | getPricing | bearer | 308 |

## `bookings`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/bookings` | createBooking | bearer | 310 |
| POST | `/v1/bookings/{booking_id}/cancel` | cancelPendingBooking | bearer | 311 |
| GET | `/v1/bookings` | listBookings | bearer | 320 |

## `payments`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/payments` | createPayment | bearer | 312 |
| POST | `/v1/payments/mark-paid` | markPaymentPaid | bearer | 313 |
| GET | `/v1/payments/{reference}` | getPaymentStatus | bearer | 315 |

## `config`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/config/payment` | paymentConfigHandler | publik | 317 |

## `webhooks`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/webhooks/payment` | paymentWebhook | signature | 319 |

## `care-packages`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/care-packages` | createCarePackage | bearer | 322 |
| GET | `/v1/care-packages` | listCarePackages | bearer | 323 |
| POST | `/v1/care-packages/{package_id}/cancel` | cancelPendingCarePackage | bearer | 324 |

## `care-sessions`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/care-sessions` | scheduleSession | bearer | 325 |
| GET | `/v1/care-sessions` | listCareSessions | bearer | 326 |
| GET | `/v1/care-sessions/{session_id}/note-context` | careSessionNoteContext | bearer | 327 |
| PATCH | `/v1/care-sessions/{session_id}` | updateCareSession | bearer | 328 |
| POST | `/v1/care-sessions/{session_id}/reschedule` | rescheduleCareSession | bearer | 329 |
| GET | `/v1/care-sessions/{session_id}/reschedule-slots` | careRescheduleSlots | bearer | 330 |
| POST | `/v1/care-sessions/{session_id}/reschedule-offers` | createCareRescheduleOffer | bearer | 331 |
| PATCH | `/v1/care-sessions/{session_id}/reschedule-offers/{offer_id}` | resolveCareRescheduleOffer | bearer | 332 |
| POST | `/v1/care-sessions/{session_id}/meet-link` | ensureMeetLinkHandler | bearer | 334 |
| PUT | `/v1/care-sessions/{session_id}/meet-link` | setManualMeetLinkHandler | bearer | 337 |
| POST | `/v1/care-sessions/{session_id}/refund` | refundCareSession | bearer | 347 |

## `google`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/google/status` | googleStatusHandler | bearer | 339 |

## `professionals`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/professionals/{professional_id}/meet-status` | meetStatusHandler | bearer | 343 |

## `meet`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/meet/quick` | createQuickMeet | bearer | 345 |

## `care-refunds`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/care-refunds` | listCareRefunds | bearer | 348 |

## `chat-permission`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/chat-permission` | chatPermission | bearer | 349 |

## `professional`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/professional/time-off` | listTimeOff | bearer | 351 |
| POST | `/v1/professional/time-off` | addTimeOff | bearer | 352 |
| DELETE | `/v1/professional/time-off/{id}` | deleteTimeOff | bearer | 353 |
| PUT | `/v1/professional/pricing` | updatePricing | bearer | 354 |
| GET | `/v1/professional/schedules` | listMySchedules | bearer | 355 |
| PUT | `/v1/professional/schedules` | updateMySchedules | bearer | 356 |
| DELETE | `/v1/professional/schedules/{id}` | deleteMySchedule | bearer | 358 |

## `review-entitlements`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/review-entitlements` | listReviewEntitlements | bearer | 361 |
| POST | `/v1/review-entitlements/prompt` | claimReviewPrompt | bearer | 362 |

## `earnings`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/earnings` | earningsSummary | bearer | 363 |
| POST | `/v1/earnings/payout` | requestPayoutAll | bearer | 365 |
| POST | `/v1/earnings/{earning_id}/payout` | requestPayout | bearer | 366 |

## `e-prescriptions`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| POST | `/v1/e-prescriptions` | createEPrescription | bearer | 367 |
| GET | `/v1/e-prescriptions` | listEPrescriptions | bearer | 368 |
| GET | `/v1/e-prescriptions/{id}` | getEPrescription | bearer | 369 |
| PUT | `/v1/e-prescriptions/{id}` | updateEPrescription | bearer | 370 |
| DELETE | `/v1/e-prescriptions/{id}` | deleteEPrescription | bearer | 371 |
| GET | `/v1/e-prescriptions/verify` | verifyEPrescriptionQR | publik | 373 |

## `health-record`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/health-record` | getHealthRecord | bearer | 375 |
| PUT | `/v1/health-record` | updateHealthRecord | bearer | 376 |
| GET | `/v1/health-record/access` | getHealthRecordAccess | bearer | 377 |
| GET | `/v1/health-record/allergies` | listHealthRecordAllergies | bearer | 378 |
| POST | `/v1/health-record/allergies` | createHealthRecordAllergy | bearer | 379 |
| PUT | `/v1/health-record/allergies/{allergy_id}` | updateHealthRecordAllergy | bearer | 380 |
| DELETE | `/v1/health-record/allergies/{allergy_id}` | deleteHealthRecordAllergy | bearer | 381 |

## `goals`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/goals` | listGoals | bearer | 383 |
| POST | `/v1/goals` | createGoal | bearer | 384 |
| PATCH | `/v1/goals/{goal_id}` | updateGoal | bearer | 385 |
| DELETE | `/v1/goals/{goal_id}` | deleteGoal | bearer | 386 |

## `habit-logs`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/habit-logs` | listHabitLogs | bearer | 387 |
| POST | `/v1/habit-logs` | logHabit | bearer | 388 |

## `therapy-submissions`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/therapy-submissions` | listTherapySubmissions | bearer | 390 |
| POST | `/v1/therapy-submissions` | createTherapySubmission | bearer | 391 |
| GET | `/v1/therapy-submissions/{submission_id}` | getTherapySubmission | bearer | 392 |
| PUT | `/v1/therapy-submissions/{submission_id}` | updateTherapySubmission | bearer | 393 |
| POST | `/v1/therapy-submissions/{submission_id}/share` | shareTherapySubmission | bearer | 394 |
| DELETE | `/v1/therapy-submissions/{submission_id}` | deleteTherapySubmission | bearer | 395 |

## `admin`

| Method | Path | Handler | Auth | Baris |
|---|---|---|---|---:|
| GET | `/v1/admin/users` | listAdminUsers | bearer (admin) | 397 |
| PATCH | `/v1/admin/users/{user_id}` | updateAdminUser | bearer (admin) | 398 |
| DELETE | `/v1/admin/users/{user_id}` | deleteAdminUser | bearer (admin) | 399 |
| GET | `/v1/admin/credentials/pending` | listPendingCredentials | bearer (admin) | 400 |
| POST | `/v1/admin/credentials/{id}/verify` | verifyCredential | bearer (admin) | 401 |
| POST | `/v1/admin/doctors` | createAdminDoctor | bearer (admin) | 402 |
| GET | `/v1/admin/doctors` | listAdminDoctors | bearer (admin) | 403 |
| GET | `/v1/admin/doctors/{user_id}` | getAdminDoctor | bearer (admin) | 404 |
| PUT | `/v1/admin/doctors/{user_id}` | updateAdminDoctor | bearer (admin) | 405 |
| GET | `/v1/admin/overview` | adminOverview | bearer (admin) | 410 |
| GET | `/v1/admin/payments` | listAdminPayments | bearer (admin) | 411 |
| GET | `/v1/admin/payments/{payment_id}` | getAdminPayment | bearer (admin) | 412 |
| POST | `/v1/admin/payments/{payment_id}/override` | overrideAdminPayment | bearer (admin) | 413 |
| GET | `/v1/admin/pricing` | listAdminPricing | bearer (admin) | 414 |
| PUT | `/v1/admin/pricing/{professional_id}` | updateAdminPricing | bearer (admin) | 415 |
| GET | `/v1/admin/refunds` | listAdminRefunds | bearer (admin) | 416 |
| POST | `/v1/admin/users/{user_id}/reset-password` | resetAdminUserPassword | bearer (admin) | 417 |
| POST | `/v1/admin/users/{user_id}/revoke-sessions` | revokeAdminUserSessions | bearer (admin) | 418 |

