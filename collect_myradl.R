# MyRadl (nextbike_ml) GBFS collector: one poll per run. All times are UTC.
#   station_status  every poll: bikes per station and type (346 classic, 348 e-bike)
#   bike_events     changes between two polls: appear, disappear, move, battery
#                   ("disappear" is not always a trip: bikes are also relocated
#                   and their ids can change)
#   bike_full       all bikes, first poll of the day
#   daily_raw       stations, prices, zones... once a day
#   runs            one line per poll; use it to find gaps
data_dir <- Sys.getenv("MYRADL_DIR", "work")
base_url <- Sys.getenv("MYRADL_URL",
                       "https://gbfs.nextbike.net/maps/gbfs/v2/nextbike_ml/en")

suppressPackageStartupMessages(library(jsonlite))
options(timeout = 60, scipen = 999, digits = 10)

for (d in c("station_status", "bike_events", "bike_full", "daily_raw"))
  dir.create(file.path(data_dir, d), recursive = TRUE, showWarnings = FALSE)

polled <- as.POSIXct(Sys.time(), tz = "UTC")
stamp  <- format(polled, "%Y-%m-%dT%H:%M:%SZ", tz = "UTC")
day    <- format(polled, "%Y-%m-%d", tz = "UTC")

append_csv <- function(df, path) {
  if (nrow(df) == 0) return(invisible())
  new <- !file.exists(path)
  write.table(df, path, sep = ",", row.names = FALSE, col.names = new,
              append = !new, na = "", qmethod = "double")
}

fetch <- function(feed, dest = tempfile(fileext = ".json"), tries = 3) {
  for (i in seq_len(tries)) {
    ok <- tryCatch({
      download.file(paste0(base_url, "/", feed, ".json"), dest, quiet = TRUE, mode = "wb")
      validate(paste(readLines(dest, warn = FALSE, encoding = "UTF-8"), collapse = "\n"))
    }, error = function(e) FALSE, warning = function(w) FALSE)
    if (isTRUE(as.logical(ok))) return(dest)
    if (i < tries) Sys.sleep(5)
  }
  stop("could not download ", feed)
}

col <- function(df, name, default = NA) if (name %in% names(df)) df[[name]] else rep(default, nrow(df))

get_stations <- function() {
  j <- fromJSON(fetch("station_status"))
  s <- j$data$stations
  if (!NROW(s)) stop("empty station_status")
  count <- function(type) vapply(s$vehicle_types_available, function(v)
    if (is.data.frame(v)) sum(v$count[v$vehicle_type_id == type]) else 0, numeric(1))
  data.frame(polled_utc = stamp, feed_updated = j$last_updated,
             station_id = s$station_id, bikes = s$num_bikes_available,
             classic = count("346"), ebike = count("348"),
             renting = as.integer(s$is_renting), returning = as.integer(s$is_returning))
}

get_bikes <- function() {
  j <- fromJSON(fetch("free_bike_status"))
  b <- j$data$bikes
  if (!NROW(b)) stop("empty free_bike_status")
  data.frame(bike_id = b$bike_id, type = b$vehicle_type_id,
             station_id = as.character(col(b, "station_id")), lat = b$lat, lon = b$lon,
             battery = as.numeric(col(b, "current_fuel_percent")),
             reserved = as.integer(b$is_reserved), disabled = as.integer(b$is_disabled))
}

run <- function() {
  # Once a day: slow-changing feeds. A failure here must not stop the poll.
  raw <- file.path(data_dir, "daily_raw", day)
  dir.create(raw, showWarnings = FALSE)
  for (f in c("station_information", "system_regions", "system_pricing_plans",
              "vehicle_types", "geofencing_zones", "system_information")) {
    dest <- file.path(raw, paste0(f, ".json"))
    if (!file.exists(dest)) try(file.copy(fetch(f), dest), silent = TRUE)
  }

  st <- get_stations()
  append_csv(st, file.path(data_dir, "station_status", paste0(day, ".csv")))

  now <- get_bikes()
  full <- file.path(data_dir, "bike_full", paste0(day, ".csv"))
  if (!file.exists(full)) append_csv(cbind(polled_utc = stamp, now), full)

  state <- file.path(data_dir, "last_state.rds")
  n_ev <- 0
  if (file.exists(state)) {
    last <- readRDS(state); old <- last$bikes
    i <- match(now$bike_id, old$bike_id)
    both <- which(!is.na(i)); o <- old[i[both], ]; n <- now[both, ]
    moved <- !(paste(n$station_id, n$lat, n$lon) == paste(o$station_id, o$lat, o$lon))
    batt  <- !moved & !is.na(n$battery) & !is.na(o$battery) & n$battery != o$battery
    ev <- function(event, d) if (nrow(d)) cbind(prev_poll_utc = last$stamp, polled_utc = stamp, event = event, d)
    events <- rbind(ev("disappear", old[!old$bike_id %in% now$bike_id, ]),
                    ev("appear", now[is.na(i), ]),
                    ev("move", n[moved, ]), ev("battery", n[batt, ]))
    if (!is.null(events)) {
      append_csv(events, file.path(data_dir, "bike_events", paste0(day, ".csv")))
      n_ev <- nrow(events)
    }
  }
  saveRDS(list(stamp = stamp, bikes = now), paste0(state, ".tmp"))
  file.rename(paste0(state, ".tmp"), state)
  data.frame(polled_utc = stamp, status = "ok", stations = nrow(st),
             bikes = nrow(now), events = n_ev, message = "")
}

res <- tryCatch(run(), error = function(e)
  data.frame(polled_utc = stamp, status = "error", stations = NA, bikes = NA,
             events = NA, message = gsub("[\r\n]+", " ", conditionMessage(e))))
append_csv(res, file.path(data_dir, "runs.csv"))
print(res)
