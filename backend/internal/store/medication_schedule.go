package store

import (
	"encoding/json"
	"errors"
	"fmt"
	"malva/backend/internal/clock"
	"math"
	"time"
)

// medicationDoseWindow identifies the single dose that can be recorded at at.
// Calendar routines close at midnight WIB. Legacy intervals over 24 hours use the original anchor.
func medicationDoseWindow(raw json.RawMessage, at time.Time) (start, end time.Time, dailyLimit int) {
	var routine struct {
		Times          []string `json:"times"`
		Weekdays       []int    `json:"weekdays"`
		StartAt        string   `json:"start_at"`
		IntervalHours  int      `json:"interval_hours"`
		IntervalDays   int      `json:"interval_days"`
		IntervalMonths int      `json:"interval_months"`
	}
	_ = json.Unmarshal(raw, &routine)
	at = at.In(clock.Location())
	day := time.Date(at.Year(), at.Month(), at.Day(), 0, 0, 0, 0, at.Location())
	end = day.AddDate(0, 0, 1)
	anchor, _ := time.ParseInLocation(time.RFC3339, routine.StartAt, at.Location())
	if !anchor.IsZero() && at.Before(anchor) {
		return time.Time{}, end, 0
	}
	dueWeekday := func(t time.Time) bool {
		weekday := (int(t.Weekday())+6)%7 + 1
		for _, allowed := range routine.Weekdays {
			if weekday == allowed {
				return true
			}
		}
		return len(routine.Weekdays) == 0
	}
	if len(routine.Times) == 0 {
		if !dueWeekday(day) {
			return time.Time{}, end, 0
		}
		return day, end, 1
	}
	if routine.IntervalHours > 24 && !anchor.IsZero() {
		step := time.Duration(routine.IntervalHours) * time.Hour
		candidate := anchor.Add(at.Sub(anchor) / step * step)
		if dueWeekday(candidate) {
			return candidate, candidate.Add(step), 0
		}
		return time.Time{}, end, 0
	}
	anchor = anchor.In(at.Location())
	if !dueWeekday(day) {
		return time.Time{}, end, 0
	}
	if routine.IntervalHours > 0 && routine.IntervalHours <= 24 {
		wallTime, err := time.ParseInLocation("15:04", routine.Times[0], at.Location())
		if err != nil {
			return time.Time{}, end, 0
		}
		first := day.Add(time.Duration(wallTime.Hour())*time.Hour + time.Duration(wallTime.Minute())*time.Minute)
		step := time.Duration(routine.IntervalHours) * time.Hour
		for due := first; due.Before(end); due = due.Add(step) {
			if !anchor.IsZero() && due.Before(anchor) {
				continue
			}
			if due.After(at) {
				return start, due, 0
			}
			start = due
		}
		return start, end, 0
	}
	if routine.IntervalDays > 1 {
		anchorDay := time.Date(anchor.Year(), anchor.Month(), anchor.Day(), 0, 0, 0, 0, at.Location())
		if int(day.Sub(anchorDay).Hours()/24)%routine.IntervalDays != 0 {
			return time.Time{}, end, 0
		}
	}
	if routine.IntervalMonths > 0 {
		elapsed := (day.Year()-anchor.Year())*12 + int(day.Month()-anchor.Month())
		lastDay := time.Date(day.Year(), day.Month()+1, 0, 0, 0, 0, 0, at.Location()).Day()
		if elapsed < 0 || elapsed%routine.IntervalMonths != 0 || day.Day() != min(anchor.Day(), lastDay) {
			return time.Time{}, end, 0
		}
	}
	for _, label := range routine.Times {
		wallTime, err := time.ParseInLocation("15:04", label, at.Location())
		if err != nil {
			continue
		}
		due := day.Add(time.Duration(wallTime.Hour())*time.Hour + time.Duration(wallTime.Minute())*time.Minute)
		if !anchor.IsZero() && due.Before(anchor) {
			continue
		}
		if due.After(at) {
			if due.Before(end) {
				end = due
			}
		} else if due.After(start) {
			start = due
		}
	}
	return start, end, len(routine.Times)
}

func medicationStockDebit(raw json.RawMessage, form string, due time.Time) float64 {
	var routine struct {
		Times         []string           `json:"times"`
		IntervalHours int                `json:"interval_hours"`
		UnitsPerDose  int                `json:"units_per_dose"`
		Amounts       map[string]float64 `json:"dose_amounts"`
	}
	_ = json.Unmarshal(raw, &routine)
	// New syrup schedules track bottles. A spoon cannot be converted without volume.
	if routine.Amounts != nil && form == "Sirup" {
		return 0
	}
	label := due.In(clock.Location()).Format("15:04")
	if routine.IntervalHours > 0 && len(routine.Times) != 0 {
		label = routine.Times[0]
	}
	if amount := routine.Amounts[label]; amount > 0 {
		return amount
	}
	return float64(max(routine.UnitsPerDose, 1))
}

// ValidateMedicationSchedule keeps legacy daily reminders compatible while rejecting malformed clinical routines.
func ValidateMedicationSchedule(raw json.RawMessage) error {
	if len(raw) == 0 || string(raw) == "{}" {
		return nil
	}
	var v struct {
		Times          []string           `json:"times"`
		Weekdays       []int              `json:"weekdays"`
		StartAt        string             `json:"start_at"`
		IntervalHours  int                `json:"interval_hours"`
		IntervalDays   int                `json:"interval_days"`
		IntervalMonths json.RawMessage    `json:"interval_months"`
		UnitsPerDose   int                `json:"units_per_dose"`
		RefillEnabled  bool               `json:"refill_enabled"`
		Amounts        map[string]float64 `json:"dose_amounts"`
		HalfUsed       bool               `json:"stock_half_used"`
	}
	if err := json.Unmarshal(raw, &v); err != nil {
		return errors.New("jadwal obat tidak valid")
	}
	months := 0
	if len(v.IntervalMonths) > 0 {
		var parsed *int
		if err := json.Unmarshal(v.IntervalMonths, &parsed); err != nil || parsed == nil {
			return errors.New("interval bulan obat wajib bilangan bulat")
		}
		months = *parsed
	}
	// An explicit empty array is a flexible routine with no dose-time reminder.
	// Missing/null times remain invalid, and intervals still require dose times.
	hasInterval := v.IntervalHours != 0 || v.IntervalDays != 0 || months != 0
	conflictingIntervals := (v.IntervalHours > 0 && (v.IntervalDays > 0 || months > 0)) || (v.IntervalDays > 0 && months > 0)
	if v.Times == nil || len(v.Times) > 10 || (len(v.Times) == 0 && hasInterval) || len(v.Weekdays) < 1 || v.UnitsPerDose < 1 || v.UnitsPerDose > 1000 || v.IntervalHours < 0 || v.IntervalHours > 168 || v.IntervalDays < 0 || v.IntervalDays > 365 || months < 0 || months > 12 || conflictingIntervals {
		return errors.New("jadwal, hari, dan jumlah per dosis wajib valid")
	}
	seen := map[string]bool{}
	for _, t := range v.Times {
		var h, m int
		if _, err := fmt.Sscanf(t, "%02d:%02d", &h, &m); err != nil || h < 0 || h > 23 || m < 0 || m > 59 || fmt.Sprintf("%02d:%02d", h, m) != t || seen[t] {
			return errors.New("jam obat tidak valid atau berulang")
		}
		seen[t] = true
	}
	for label, amount := range v.Amounts {
		if !seen[label] || amount < .5 || amount > 1000 || math.Mod(amount, .5) != 0 {
			return errors.New("takaran minum wajib sesuai jam dan kelipatan 0,5")
		}
	}
	days := map[int]bool{}
	for _, d := range v.Weekdays {
		if d < 1 || d > 7 || days[d] {
			return errors.New("hari obat tidak valid")
		}
		days[d] = true
	}
	t, err := time.ParseInLocation(time.RFC3339, v.StartAt, clock.Location())
	if err != nil {
		return errors.New("tanggal mulai obat tidak valid")
	}
	_, offset := t.Zone()
	if offset != 7*3600 {
		return errors.New("tanggal mulai obat wajib WIB")
	}

	weekday := int(t.Weekday())
	if weekday == 0 {
		weekday = 7
	}
	if (v.IntervalHours == 168 || (v.IntervalDays > 0 && v.IntervalDays%7 == 0)) && !days[weekday] {
		return errors.New("hari terpilih tidak sesuai tanggal mulai dan interval obat")
	}
	return nil
}
