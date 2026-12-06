# os-clone developer helpers.
.PHONY: test integration

test:
	python3 -m unittest discover -s tests -v

# A full copy on loop devices, in a privileged amd64 Debian 13 container.
integration:
	for layout in split single; do \
		docker run --rm --privileged --platform linux/amd64 -e LAYOUT=$$layout \
			-v "$(CURDIR)/..":/src:ro debian:trixie bash /src/os-clone/tests/integration.sh || exit 1; \
	done
