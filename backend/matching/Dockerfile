FROM python:3.12-slim
WORKDIR /app
ENV PYTHONUNBUFFERED=1 HF_HOME=/opt/models PORT=8080
RUN pip install --no-cache-dir torch==2.5.1 torchvision==0.20.1 --index-url https://download.pytorch.org/whl/cpu
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY encoder.py fashion_model.json ./
RUN python -c 'from encoder import load_encoder; load_encoder()'
COPY index/ index/
COPY server.py NOTICE.md MODEL-LICENSE.txt ./
ENV HF_HUB_OFFLINE=1
CMD exec gunicorn --bind :$PORT --workers 1 --threads 1 --timeout 120 server:app
