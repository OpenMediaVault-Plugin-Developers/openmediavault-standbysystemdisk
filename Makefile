# Developer helpers. The package itself builds with plain debhelper.
.PHONY: test deb docker-deb docker-check deploy clean

test:
	python3 -m unittest discover -s tests -v
	$(MAKE) -C os-clone test

# Requires a Debian 13 build host: apt install build-essential debhelper fakeroot
deb:
	dpkg-buildpackage -us -uc -b

# Build on any Docker host (e.g. macOS); the .deb lands in dist/.
DEBIAN_IMAGE ?= debian:trixie
docker-deb:
	mkdir -p dist
	docker run --rm -v "$(CURDIR)":/src:ro -v "$(CURDIR)/dist":/dist $(DEBIAN_IMAGE) sh -ec '\
		apt-get update -qq && \
		apt-get install -y -qq --no-install-recommends build-essential debhelper fakeroot python3 >/dev/null && \
		cp -r /src /build && cd /build && rm -rf dist && \
		dpkg-buildpackage -us -uc -b && cp ../*.deb /dist/'
	ls -l dist/*.deb

# What CI checks, in Docker: tests with YAML, PHP syntax, shell syntax,
# the build and lintian.
docker-check:
	docker run --rm -v "$(CURDIR)":/src:ro $(DEBIAN_IMAGE) sh -ec '\
		apt-get update -qq && \
		apt-get install -y -qq --no-install-recommends git build-essential debhelper fakeroot lintian python3 python3-yaml php-cli >/dev/null && \
		cp -r /src /build && cd /build && rm -rf dist && \
		python3 -m unittest discover -s tests && python3 -m unittest discover -s os-clone/tests && \
		for f in usr/share/openmediavault/engined/*/*.inc; do php -l "$$f"; done && \
		for f in debian/postinst debian/prerm debian/postrm tools/*.sh tools/fake-os-clone usr/share/openmediavault/confdb/*/*.sh; do sh -n "$$f"; done && \
		dpkg-buildpackage -us -uc -b >/dev/null && \
		lintian --fail-on error ../*.changes'

# Install the newest dist/*.deb on a test NAS: make deploy NAS=root@host
deploy:
	tools/nas-deploy.sh $(NAS)

clean:
	fakeroot debian/rules clean
