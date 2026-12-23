FROM mcr.microsoft.com/powershell:7.5-ubuntu-24.04@sha256:042240d57ec9e47e511033b92625a8d95875ee5860af3015992c248b58a8be81

# LÖVE's post-install script requires its manual, excluded by the minimal base image.
RUN printf 'path-include=/usr/share/man/man6/\npath-include=/usr/share/man/man6/love*\n' > /etc/dpkg/dpkg.cfg.d/zz-love-manpages \
    && apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
       love=11.5-1build1 luajit libluajit-5.1-dev luarocks build-essential \
       python3 git ca-certificates \
    && apt-get clean

RUN luarocks --lua-version=5.1 --tree=/opt/rocks install luafilesystem 1.9.0 LUA_INCDIR=/usr/include/luajit-2.1 \
    && luarocks --lua-version=5.1 --tree=/opt/rocks install luasystem 0.7.1 LUA_INCDIR=/usr/include/luajit-2.1 \
    && luarocks --lua-version=5.1 --tree=/opt/rocks install lua-term 0.8 LUA_INCDIR=/usr/include/luajit-2.1 \
    && luarocks --lua-version=5.1 --tree=/opt/rocks install luasocket 3.1.0-1 LUA_INCDIR=/usr/include/luajit-2.1 \
    && luarocks --lua-version=5.1 --tree=/opt/rocks install busted 2.3.0 LUA_INCDIR=/usr/include/luajit-2.1 \
    && luarocks --lua-version=5.1 --tree=/opt/rocks install luacheck 1.2.0 LUA_INCDIR=/usr/include/luajit-2.1

RUN luarocks --lua-version=5.1 --tree=/opt/rocks install dkjson 2.11

ENV LUA_PATH="/opt/rocks/share/lua/5.1/?.lua;/opt/rocks/share/lua/5.1/?/init.lua;;"
ENV LUA_CPATH="/opt/rocks/lib/lua/5.1/?.so;;"
ENV SDL_VIDEODRIVER=dummy
WORKDIR /workspace
ENTRYPOINT ["pwsh", "-NoProfile", "-File", "tools/ci-linux.ps1"]
