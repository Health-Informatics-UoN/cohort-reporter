`%||%` <- function(a, b) if (is.null(a)) b else a

# x, unless it is NULL, "" or a single NA
optOr <- function(x, default) {
  if (is.null(x) || identical(x, "") || (length(x) == 1 && is.atomic(x) && is.na(x))) default else x
}

# "a, b,c" -> c("a", "b", "c"); NULL stays NULL
splitComma <- function(x) {
  if (is.null(x) || isTRUE(x)) return(NULL)
  out <- trimws(strsplit(x, ",", fixed = TRUE)[[1]])
  out[nzchar(out)]
}

nullIfEmpty <- function(x) if (length(x) == 0) NULL else x

# Lower snake case, as omopgenerics expects for cohort names
toSnakeCase <- function(x) {
  x <- gsub("[^a-z0-9]+", "_", tolower(x))
  gsub("^_+|_+$", "", x)
}

pkgVersions <- function(pkgs) {
  stats::setNames(lapply(pkgs, function(p)
    tryCatch(as.character(utils::packageVersion(p)), error = function(e) NA_character_)), pkgs)
}
