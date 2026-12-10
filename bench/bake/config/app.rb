require_relative "lib/config"

p Config::CONF.size
p Config::CONF["section7"]["key3"]
