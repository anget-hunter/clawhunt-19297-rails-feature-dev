FROM ruby:3.3.6-slim

# 可选：构建时把 rubygems.org 换成镜像（默认不换）
ARG RUBYGEMS_MIRROR=""

ENV RAILS_ENV=development \
    RAILS_LOG_TO_STDOUT=1 \
    BUNDLE_JOBS=4 \
    BUNDLE_RETRY=3

RUN apt-get update -y \
 && apt-get install -y --no-install-recommends build-essential libpq-dev libyaml-dev pkg-config \
 && rm -rf /var/lib/apt/lists/*

WORKDIR /app

# 依赖在构建期联网还原；Gemfile.lock 决定版本
COPY Gemfile Gemfile.lock ./
RUN if [ -n "$RUBYGEMS_MIRROR" ]; then bundle config set --local mirror.https://rubygems.org "$RUBYGEMS_MIRROR"; fi \
 && bundle install

COPY . .
RUN chmod +x bin/rails bin/rake

EXPOSE 3000
CMD ["bin/rails", "server", "-b", "0.0.0.0", "-p", "3000"]
