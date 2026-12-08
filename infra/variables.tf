variable "my_ip" {
  description = "My own address with /32 on it; only it reaches the app"
  type        = string
}

variable "repo_url" {
  description = "The app's public git repo, cloned on the instance"
  type        = string
}

variable "git_ref" {
  description = "The tag or branch to run; a new one replaces the instance"
  type        = string
}
