// semantic-release config, used by the release job in .github/workflows/release.yml.
// Reads conventional commits on main since the last tag: fix: -> patch, feat: -> minor,
// a "BREAKING CHANGE:" footer -> major (the angular preset ignores "feat!:"). Tags are bare versions (1.2.3).
module.exports = {
  branches: ["main"],
  tagFormat: "${version}",
  repositoryUrl: "https://github.com/Health-Informatics-UoN/cohort-reporter.git",
  preset: "angular", // same as the other org repos
  plugins: [
    "@semantic-release/commit-analyzer",
    "@semantic-release/release-notes-generator",
    "@semantic-release/github",
  ],
};
