//! Times in the workshop's language.

use chrono::{DateTime, Datelike, Local, Timelike, Utc};

const DAYS: [(&str, &str); 7] = [("الاتنين", "Monday"), ("التلات", "Tuesday"), ("الأربع", "Wednesday"), ("الخميس", "Thursday"), ("الجمعة", "Friday"), ("السبت", "Saturday"), ("الأحد", "Sunday")];
const MONTHS: [(&str, &str); 12] = [
    ("يناير", "January"),
    ("فبراير", "February"),
    ("مارس", "March"),
    ("أبريل", "April"),
    ("مايو", "May"),
    ("يونيو", "June"),
    ("يوليو", "July"),
    ("أغسطس", "August"),
    ("سبتمبر", "September"),
    ("أكتوبر", "October"),
    ("نوفمبر", "November"),
    ("ديسمبر", "December"),
];

pub fn clock(moment: DateTime<Utc>, arabic: bool) -> String {
    let local = moment.with_timezone(&Local);
    let (afternoon, hour) = local.hour12();
    let half = match (afternoon, arabic) {
        (true, true) => "م",
        (false, true) => "ص",
        (true, false) => "PM",
        (false, false) => "AM",
    };
    format!("{hour}:{:02} {half}", local.minute())
}

/// With its day unless that is today, so that next week's time is not read as tonight's.
pub fn moment(moment: DateTime<Utc>, arabic: bool) -> String {
    let local = moment.with_timezone(&Local);
    if local.date_naive() == Local::now().date_naive() {
        return clock(moment, arabic);
    }
    let day = DAYS[local.weekday().num_days_from_monday() as usize];
    let month = MONTHS[local.month0() as usize];
    if arabic {
        format!("{} {} {}، {}", day.0, local.day(), month.0, clock(moment, true))
    } else {
        format!("{}, {} {}, {}", day.1, month.1, local.day(), clock(moment, false))
    }
}
