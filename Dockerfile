ARG RUBY_VERSION=3.3.14

FROM rubylang/ruby:$RUBY_VERSION-dev-jammy

RUN apt update && apt -y install \
  imagemagick \
  zip \
  ghostscript \
  libpng-dev \
  libvips \
  libvips-dev \
  libvips-tools \
  graphicsmagick \
  ffmpeg \
  libreoffice \
  git \
  dcraw \
  libopenjp2-tools \
  libyaml-dev

# Kakadu is optional, and its Linux build is x86-64 only.
ARG KAKADU_ZIP
COPY Dockerfile ${KAKADU_ZIP}.zip* /opt/kakadu/
RUN if [ -n "$KAKADU_ZIP" ]; then \
      cd /opt/kakadu \
      && unzip -q "$KAKADU_ZIP.zip" \
      && cp "$KAKADU_ZIP"/*.so /usr/lib \
      && cp "$KAKADU_ZIP"/kdu_* /usr/bin \
      && kdu_compress -version; \
    fi

RUN sed -i 's/policy domain="coder" rights="none" pattern="PDF"/policy domain="coder" rights="read|write" pattern="PDF"/' /etc/ImageMagick-6/policy.xml
RUN sed -i 's/decode="dng:decode" command=".*"\/>$/decode="dng:decode" command="\&quot\;dcraw\&quot\; -c -q 3 -H 5 -w \&quot\;\%i\&quot\; \| \&quot\;convert\&quot\; - \&quot\;\%u\.png\&quot\;"\/>/' /etc/ImageMagick-6/delegates.xml

RUN addgroup --system --gid 1001 app && \
  adduser --system --ingroup app --uid 1001 --shell /bin/sh --home /app app

WORKDIR /app/samvera/hydra-derivatives
COPY Gemfile* hydra-derivatives.gemspec VERSION ./
RUN gem install bundler -v '~> 2.1' && bundle install --jobs=3 --retry=3
COPY ./ ./

CMD ["bundle", "exec", "rspec"]
